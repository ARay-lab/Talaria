from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from typing import Any


@dataclass
class _Call:
    name: str
    positional: list[Any]
    named: dict[str, Any]


@dataclass
class _Ref:
    name: str


@dataclass
class OpenUIChoiceGroupMeta:
    id: str
    title: str | None = None
    explicit_title: bool = False
    multi: bool = False
    options: dict[str, str] = field(default_factory=dict)
    option_order: list[str] = field(default_factory=list)


@dataclass
class OpenUIMetadata:
    card_title: str | None = None
    actions: dict[str, str] = field(default_factory=dict)
    choices: dict[str, OpenUIChoiceGroupMeta] = field(default_factory=dict)
    choice_order: list[str] = field(default_factory=list)
    fields: dict[str, str] = field(default_factory=dict)
    field_order: list[str] = field(default_factory=list)
    forms: list[tuple[set[str], str]] = field(default_factory=list)

    def action_label(self, action_id: str, payload: dict[str, Any]) -> str | None:
        button = self.actions.get(action_id)
        if action_id != "submit" or not self.forms:
            return button or ("提交" if action_id == "submit" else None)
        # Legacy ActionButtons repeat the action ID inside the payload.
        # QuickForm submits the shared form values without that marker.
        if payload.get("action_id") == action_id:
            return button or "提交"
        values = payload.get("values")
        if not isinstance(values, dict) and button:
            return "提交"
        keys = set(values) if isinstance(values, dict) else set()
        matches = [label for names, label in self.forms if keys <= names]
        return matches[0] if len(matches) == 1 else "提交"


def _scan_statements(source: str) -> list[str]:
    statements: list[str] = []
    buf: list[str] = []
    depth_paren = 0
    depth_bracket = 0
    depth_brace = 0
    quote: str | None = None
    escaped = False
    in_comment = False

    def flush() -> None:
        text = "".join(buf).strip()
        if text:
            statements.append(text)
        buf.clear()

    i = 0
    n = len(source)
    while i < n:
        c = source[i]
        if in_comment:
            if c != "\n":
                i += 1
                continue
            in_comment = False  # Process the statement delimiter below.
        if quote is not None:
            buf.append(c)
            if escaped:
                escaped = False
            elif c == "\\":
                escaped = True
            elif c == quote:
                quote = None
            i += 1
            continue
        if c in ('"', "'"):
            quote = c
            buf.append(c)
            i += 1
            continue
        if c == "/" and i + 1 < n and source[i + 1] == "/":
            in_comment = True
            i += 2
            continue
        if c == "#":
            in_comment = True
            i += 1
            continue
        if c == "\n":
            if depth_paren == 0 and depth_bracket == 0 and depth_brace == 0:
                flush()
            else:
                buf.append(" ")
            i += 1
            continue
        buf.append(c)
        if c == "(":
            depth_paren += 1
        elif c == ")" and depth_paren > 0:
            depth_paren -= 1
        elif c == "[":
            depth_bracket += 1
        elif c == "]" and depth_bracket > 0:
            depth_bracket -= 1
        elif c == "{":
            depth_brace += 1
        elif c == "}" and depth_brace > 0:
            depth_brace -= 1
        i += 1
    flush()
    return statements


class _StatementParser:
    def __init__(self, source: str) -> None:
        self.source = source
        self.pos = 0
        self.length = len(source)

    @property
    def _eof(self) -> bool:
        return self.pos >= self.length

    @property
    def _cur(self) -> str:
        return "" if self._eof else self.source[self.pos]

    def _skip_ws(self) -> None:
        while not self._eof and self._cur in " \t\r\n":
            self.pos += 1

    @staticmethod
    def _is_ident_start(c: str) -> bool:
        return c.isalpha() or c == "_"

    @staticmethod
    def _is_ident_part(c: str) -> bool:
        return c.isalnum() or c == "_"

    def _read_ident(self) -> str:
        self._skip_ws()
        if self._eof or not self._is_ident_start(self._cur):
            raise ValueError("expected identifier")
        start = self.pos
        self.pos += 1
        while not self._eof and self._is_ident_part(self._cur):
            self.pos += 1
        return self.source[start : self.pos]

    def parse(self) -> tuple[str, Any]:
        name = self._read_ident()
        self._skip_ws()
        if self._eof or self._cur != "=":
            raise ValueError("expected '='")
        self.pos += 1
        value = self._parse_value()
        self._skip_ws()
        if not self._eof:
            raise ValueError("unexpected trailing input")
        return name, value

    def _parse_value(self) -> Any:
        self._skip_ws()
        if self._eof:
            raise ValueError("unexpected eof")
        ch = self._cur
        if ch in ('"', "'"):
            return self._parse_string()
        if ch == "[":
            return self._parse_list()
        if ch == "{":
            return self._parse_map()
        if ch == "-" or ch.isdigit():
            return self._parse_number()
        if self._is_ident_start(ch):
            ident = self._read_ident()
            if ident == "true":
                return True
            if ident == "false":
                return False
            if ident == "null":
                return None
            self._skip_ws()
            if not self._eof and self._cur == "(":
                return self._parse_call(ident)
            return _Ref(ident)
        raise ValueError(f"unexpected char {ch!r}")

    def _parse_string(self) -> str:
        quote = self._cur
        self.pos += 1
        out: list[str] = []
        escapes = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "'": "'", "\\": "\\"}
        while not self._eof:
            ch = self._cur
            self.pos += 1
            if ch == quote:
                return "".join(out)
            if ch == "\\":
                if self._eof:
                    raise ValueError("unterminated escape")
                esc = self._cur
                self.pos += 1
                out.append(escapes.get(esc, esc))
            else:
                out.append(ch)
        raise ValueError("unterminated string")

    def _parse_number(self) -> int | float:
        start = self.pos
        if self._cur == "-":
            self.pos += 1
        while not self._eof and (self._cur.isdigit() or self._cur == "."):
            self.pos += 1
        raw = self.source[start : self.pos]
        if "." in raw:
            return float(raw)
        return int(raw)

    def _parse_list(self) -> list[Any]:
        self.pos += 1
        items: list[Any] = []
        while True:
            self._skip_ws()
            if self._eof:
                raise ValueError("unterminated list")
            if self._cur == "]":
                self.pos += 1
                return items
            items.append(self._parse_value())
            self._skip_ws()
            if self._eof:
                raise ValueError("unterminated list")
            if self._cur == ",":
                self.pos += 1
                self._skip_ws()
                if not self._eof and self._cur == "]":
                    self.pos += 1
                    return items
            elif self._cur == "]":
                self.pos += 1
                return items
            else:
                raise ValueError("expected ',' or ']'")

    def _parse_map(self) -> dict[str, Any]:
        self.pos += 1
        entries: dict[str, Any] = {}
        while True:
            self._skip_ws()
            if self._eof:
                raise ValueError("unterminated map")
            if self._cur == "}":
                self.pos += 1
                return entries
            if self._cur in ('"', "'"):
                key = self._parse_string()
            else:
                key = self._read_ident()
            self._skip_ws()
            if self._eof or self._cur != ":":
                raise ValueError("expected ':'")
            self.pos += 1
            entries[key] = self._parse_value()
            self._skip_ws()
            if self._eof:
                raise ValueError("unterminated map")
            if self._cur == ",":
                self.pos += 1
                self._skip_ws()
                if not self._eof and self._cur == "}":
                    self.pos += 1
                    return entries
            elif self._cur == "}":
                self.pos += 1
                return entries
            else:
                raise ValueError("expected ',' or '}'")

    def _parse_call(self, name: str) -> _Call:
        self.pos += 1
        positional: list[Any] = []
        named: dict[str, Any] = {}
        while True:
            self._skip_ws()
            if self._eof:
                raise ValueError(f"unterminated call {name}")
            if self._cur == ")":
                self.pos += 1
                return _Call(name, positional, named)
            is_named = False
            if self._is_ident_start(self._cur):
                saved = self.pos
                ident = self._read_ident()
                self._skip_ws()
                if not self._eof and self._cur == ":":
                    self.pos += 1
                    named[ident] = self._parse_value()
                    is_named = True
                else:
                    self.pos = saved
            if not is_named:
                positional.append(self._parse_value())
            self._skip_ws()
            if self._eof:
                raise ValueError(f"unterminated call {name}")
            if self._cur == ",":
                self.pos += 1
                self._skip_ws()
                if not self._eof and self._cur == ")":
                    self.pos += 1
                    return _Call(name, positional, named)
            elif self._cur == ")":
                self.pos += 1
                return _Call(name, positional, named)
            else:
                raise ValueError(f"expected ',' or ')' in {name}")


def _resolve(value: Any, defs: dict[str, Any], visiting: frozenset[str] = frozenset()) -> Any:
    if isinstance(value, _Ref):
        if value.name in visiting or value.name not in defs:
            return None
        return _resolve(defs[value.name], defs, visiting | {value.name})
    return value


def _arg(call: _Call, index: int, name: str) -> Any:
    if name in call.named:
        return call.named[name]
    if 0 <= index < len(call.positional):
        return call.positional[index]
    return None


def _as_str(value: Any, defs: dict[str, Any], visiting: frozenset[str] = frozenset()) -> str:
    resolved = _resolve(value, defs, visiting)
    if resolved is None:
        return ""
    if isinstance(resolved, bool):
        return "true" if resolved else "false"
    if isinstance(resolved, (int, float, str)):
        return str(resolved)
    return ""


def _as_bool(value: Any, defs: dict[str, Any], visiting: frozenset[str] = frozenset()) -> bool:
    resolved = _resolve(value, defs, visiting)
    if isinstance(resolved, bool):
        return resolved
    if isinstance(resolved, str):
        return resolved.lower() == "true"
    if isinstance(resolved, (int, float)):
        return resolved != 0
    return False


def _as_list(value: Any, defs: dict[str, Any], visiting: frozenset[str] = frozenset()) -> list[Any]:
    resolved = _resolve(value, defs, visiting)
    if isinstance(resolved, list):
        return resolved
    return [] if resolved is None else [resolved]


def parse_openui_metadata(dsl: str | None) -> OpenUIMetadata:
    """Best-effort metadata extraction from an OpenUI DSL string for fallback label lookup."""
    meta = OpenUIMetadata()
    if not dsl or not isinstance(dsl, str) or not dsl.strip():
        return meta

    defs: dict[str, Any] = {}
    for stmt in _scan_statements(dsl):
        try:
            key, val = _StatementParser(stmt).parse()
            defs[key] = val
        except ValueError:
            continue
    if not defs:
        return meta

    def _as_heading_text(raw: str) -> str | None:
        cleaned = raw.strip()
        if not cleaned or "\n" in cleaned or len(cleaned) > 32:
            return None
        if cleaned[-1] in "。.!！?？":
            return None
        return cleaned.rstrip(":：").strip() or None

    def walk_children(items: list[Any], depth: int, visiting: frozenset[str]) -> None:
        pending_title: str | None = None
        pending_text_heading: str | None = None
        for item in items:
            resolved = _resolve(item, defs, visiting)
            if isinstance(resolved, _Call):
                if resolved.name == "Title":
                    title_text = _as_str(_arg(resolved, 0, "text"), defs, visiting).strip()
                    if title_text:
                        if not meta.card_title:
                            meta.card_title = title_text
                        pending_title = title_text
                        pending_text_heading = None
                    continue
                if resolved.name == "Text":
                    text_val = _as_str(_arg(resolved, 0, "text"), defs, visiting)
                    pending_text_heading = _as_heading_text(text_val)
                    continue
                if resolved.name == "ChoiceList":
                    chosen_heading = (
                        pending_title
                        if (pending_title and pending_title != meta.card_title)
                        else (pending_text_heading or pending_title)
                    )
                    visit_call(resolved, depth + 1, visiting, preceding_title=chosen_heading)
                    pending_title = None
                    pending_text_heading = None
                    continue
                pending_title = None
                pending_text_heading = None
                visit_call(resolved, depth + 1, visiting)
            else:
                pending_title = None
                pending_text_heading = None
                visit_value(item, depth + 1, visiting)

    def visit_value(value: Any, depth: int, visiting: frozenset[str]) -> None:
        if depth > 24:
            return
        if isinstance(value, _Ref):
            if value.name in visiting or value.name not in defs:
                return
            visit_value(defs[value.name], depth + 1, visiting | {value.name})
            return
        if isinstance(value, list):
            walk_children(value, depth + 1, visiting)
            return
        if isinstance(value, _Call):
            visit_call(value, depth + 1, visiting)

    def visit_call(
        call: _Call,
        depth: int,
        visiting: frozenset[str],
        *,
        preceding_title: str | None = None,
    ) -> None:
        if depth > 24:
            return
        if call.name == "Card":
            explicit_title = _as_str(call.named.get("title"), defs, visiting).strip()
            if explicit_title and not meta.card_title:
                meta.card_title = explicit_title
            children_val = call.positional[0] if call.positional else call.named.get("children")
            walk_children(_as_list(children_val, defs, visiting), depth + 1, visiting)
            return
        if call.name in ("Stack", "Row", "Grid", "Tabs"):
            children_val = call.positional[0] if call.positional else (
                call.named.get("children") or call.named.get("tabs")
            )
            walk_children(_as_list(children_val, defs, visiting), depth + 1, visiting)
            return
        if call.name == "Title":
            title_text = _as_str(_arg(call, 0, "text"), defs, visiting).strip()
            if title_text and not meta.card_title:
                meta.card_title = title_text
            return
        if call.name == "ActionButtons":
            for raw_action in _as_list(_arg(call, 0, "actions"), defs, visiting):
                resolved = _resolve(raw_action, defs, visiting)
                if isinstance(resolved, _Call) and resolved.name == "Action":
                    aid = _as_str(_arg(resolved, 0, "id"), defs, visiting).strip() or "action"
                    label = _as_str(_arg(resolved, 1, "label"), defs, visiting).strip() or aid
                    meta.actions[aid] = label
                else:
                    aid = _as_str(raw_action, defs, visiting).strip()
                    if aid:
                        meta.actions[aid] = aid
            return
        if call.name == "ChoiceList":
            raw_id = _arg(call, 0, "id")
            cid = _as_str(raw_id, defs, visiting) if raw_id is not None else "decision"
            multi = _as_bool(_arg(call, 2, "multi"), defs, visiting)
            explicit_title = (
                _as_str(call.named.get("title"), defs, visiting).strip()
                or _as_str(call.named.get("label"), defs, visiting).strip()
            )
            group = OpenUIChoiceGroupMeta(
                id=cid,
                title=explicit_title or preceding_title or None,
                explicit_title=bool(explicit_title),
                multi=multi,
            )
            for raw_choice in _as_list(_arg(call, 1, "choices"), defs, visiting):
                resolved = _resolve(raw_choice, defs, visiting)
                if isinstance(resolved, _Call) and resolved.name == "Choice":
                    val = _as_str(_arg(resolved, 0, "value"), defs, visiting)
                    label = _as_str(_arg(resolved, 1, "label"), defs, visiting).strip() or val
                else:
                    val = _as_str(raw_choice, defs, visiting)
                    label = val
                group.options[val] = label.strip()
                if val not in group.option_order:
                    group.option_order.append(val)
            meta.choices[cid] = group
            if cid not in meta.choice_order:
                meta.choice_order.append(cid)
            return
        if call.name == "QuickForm":
            submit_label = _as_str(_arg(call, 1, "submit_label"), defs, visiting).strip()
            names = set()
            for raw_field in _as_list(_arg(call, 0, "fields"), defs, visiting):
                resolved = _resolve(raw_field, defs, visiting)
                if not isinstance(resolved, _Call):
                    continue
                fname = _as_str(_arg(resolved, 0, "name"), defs, visiting).strip() or "field"
                flabel = _as_str(_arg(resolved, 1, "label"), defs, visiting).strip() or fname
                names.add(fname)
                meta.fields[fname] = flabel
                if fname not in meta.field_order:
                    meta.field_order.append(fname)
            meta.forms.append((names, submit_label or "提交"))
            return

    if "root" in defs:
        visit_value(defs["root"], 0, frozenset({"root"}))
    else:
        for key, value in defs.items():
            visit_value(value, 0, frozenset({key}))

    # Avoid duplicating card_title as the sole ChoiceList's implicit group title.
    if len(meta.choices) == 1 and meta.card_title:
        only = next(iter(meta.choices.values()))
        if not only.explicit_title and only.title == meta.card_title:
            only.title = None

    return meta


def _clean_text(value: Any) -> str:
    if value is None:
        return ""
    return str(value).strip()


def _summarize_source_context(source: dict[str, Any] | None, card_title: str | None) -> str | None:
    if card_title:
        return card_title[:80]
    if not isinstance(source, dict):
        return None
    raw = _clean_text(source.get("title") or source.get("summary") or source.get("content_md"))
    if not raw:
        return None
    for line in raw.splitlines():
        cleaned = re.sub(r"^[#>*\-\s]+", "", line).strip()
        if cleaned:
            return cleaned[:80] + ("…" if len(cleaned) > 80 else "")
    return None


def _normalize_choices(
    raw_payload: dict[str, Any],
    dsl_meta: OpenUIMetadata,
    card_title: str | None,
) -> list[dict[str, Any]]:
    # Details supply display metadata. Only fall back to their values for
    # clients that omit the submission map entirely (an empty map is explicit).
    details = {}
    labels = {}
    raw_details = raw_payload.get("choice_details")
    for entry in raw_details if isinstance(raw_details, list) else []:
        if not isinstance(entry, dict):
            continue
        gid = entry.get("id")
        if not isinstance(gid, str) or gid in details:
            continue
        options = {}
        selected = entry.get("selected")
        if isinstance(selected, list):
            for item in selected:
                value = item.get("value") if isinstance(item, dict) else item
                label = _clean_text(item.get("label")) if isinstance(item, dict) else ""
                if value is not None or label:
                    options[str(value) if value is not None else label] = label
        elif isinstance(entry.get("values"), list):
            names = entry.get("labels")
            for index, item in enumerate(entry["values"]):
                if item is not None:
                    options[str(item)] = (
                        _clean_text(names[index])
                        if isinstance(names, list) and index < len(names) else ""
                    )
        details[gid] = entry
        labels[gid] = options

    choices = raw_payload.get("choices")
    if not isinstance(choices, dict):
        choices = {gid: list(options) for gid, options in labels.items()}
    result = []
    for gid in dict.fromkeys([*dsl_meta.choice_order, *details, *choices]):
        if gid not in choices:
            continue
        raw = choices[gid]
        # Choice keys are opaque. [""] is a selection, [] is not.
        items = raw if isinstance(raw, list) else [raw]
        values = list(dict.fromkeys(str(v) for v in items if v is not None))
        if not values:
            continue
        group = dsl_meta.choices.get(gid)
        entry = details.get(gid, {})
        hints = labels.get(gid, {})
        order = group.option_order if group else hints
        ranks = {value: i for i, value in enumerate(order)}
        values.sort(key=lambda value: ranks.get(value, len(ranks)))
        selected = [
            {
                "value": value,
                "label": (group.options.get(value) if group else None) or hints.get(value)
                or value.strip() or "（空值）",
            }
            for value in values
        ]
        result.append({
            "id": gid,
            "title": _clean_text(entry.get("title")) or (group.title if group else None),
            "multi": group.multi if group else bool(entry.get("multi", len(values) > 1)),
            "selected": selected,
            "values": values,
            "labels": [item["label"] for item in selected],
        })

    if len(result) == 1 and card_title and result[0].get("title") == card_title:
        # Keep the single group clean when its title duplicates the card header.
        if not _clean_text(details.get(result[0]["id"], {}).get("title")):
            result[0]["title"] = None

    return result


def _normalize_fields(raw_payload: dict[str, Any], dsl_meta: OpenUIMetadata) -> list[dict[str, str]]:
    fields = {}
    raw_fields = raw_payload.get("form_fields")
    for entry in raw_fields if isinstance(raw_fields, list) else []:
        if isinstance(entry, dict) and (name := _clean_text(entry.get("name"))):
            fields.setdefault(name, entry)

    values = raw_payload.get("values")
    if not isinstance(values, dict):
        values = {name: entry.get("value") for name, entry in fields.items()}
    result = []
    for name in dict.fromkeys([*dsl_meta.field_order, *fields, *values]):
        value = _clean_text(values.get(name))
        if value:
            label = dsl_meta.fields.get(name) or _clean_text(fields.get(name, {}).get("label"))
            result.append({"name": name, "label": label or name, "value": value})
    return result


def build_interaction_receipt(
    action: dict[str, Any],
    source: dict[str, Any] | None = None,
) -> tuple[str, str, dict[str, Any]]:
    """Build (human_readable_content_md, structured_hermes_text, interaction_metadata).

    - human_readable_content_md: concise, natural text stored in messages.content_md (no raw JSON).
    - structured_hermes_text: complete context + readable summary + structured JSON for Hermes.
    - interaction_metadata: normalized dict stored in messages.interaction_json and sent to clients.
    """
    raw_payload = dict(action.get("payload") or {})
    dsl_meta = parse_openui_metadata(
        source.get("openui_dsl") if isinstance(source, dict) else None
    )

    card_title = (
        _clean_text(raw_payload.get("card_title"))
        or dsl_meta.card_title
        or (_clean_text(source.get("title")) if isinstance(source, dict) and action.get("feed_item_id") else "")
        or None
    )
    context_summary = _summarize_source_context(source, card_title)

    action_id = _clean_text(action.get("action_id")) or None
    action_label = _clean_text(raw_payload.get("action_label")) or None
    if not action_label and action_id:
        action_label = dsl_meta.action_label(action_id, raw_payload)

    choices = _normalize_choices(raw_payload, dsl_meta, card_title)
    fields = _normalize_fields(raw_payload, dsl_meta)

    summary_lines: list[str] = []
    for group in choices:
        joined = "、".join(group["labels"])
        if group.get("title"):
            summary_lines.append(f"{group['title']}：{joined}")
        else:
            summary_lines.append(joined)
    for item in fields:
        summary_lines.append(f"{item['label']}：{item['value']}")

    has_details = bool(summary_lines)
    norm_id = (action_id or "").lower()
    norm_label = (action_label or "").strip().lower()
    is_generic_submit = (
        (norm_id in {"submit", "submit_all"} and norm_label in {"", "提交", "submit"})
        or (has_details and norm_label in {"提交", "submit"})
    )

    if not has_details:
        summary_lines.append(action_label or action_id or "已提交")
    elif action_label and not is_generic_submit:
        summary_lines.append(f"操作：{action_label}")
    elif not action_label and action_id and norm_id not in {"submit", "submit_all"}:
        summary_lines.append(f"操作：{action_id}")

    content_md = "\n".join(summary_lines)

    source_context_full = ""
    if isinstance(source, dict):
        source_context_full = _clean_text(
            source.get("content_md") or source.get("title") or source.get("summary")
        )[:500]

    # Preserve the original payload for inspection, but keep stale display
    # hints out of the structured input sent to Hermes.
    hermes_payload = raw_payload.copy()
    if "choice_details" in hermes_payload:
        hermes_payload["choice_details"] = choices
    if "form_fields" in hermes_payload:
        hermes_payload["form_fields"] = fields
    hermes_action: dict[str, Any] = {
        "card_id": action.get("card_id"),
        "message_id": action.get("message_id"),
        "feed_item_id": action.get("feed_item_id"),
        "action_id": action.get("action_id"),
        "payload": hermes_payload,
    }
    if action_label:
        hermes_action["action_label"] = action_label
    if card_title:
        hermes_action["card_title"] = card_title

    hermes_lines = ["[用户卡片交互回复]"]
    if card_title:
        hermes_lines.append(f"卡片标题: {card_title}")
    if source_context_full and source_context_full != card_title:
        hermes_lines.append(f"原卡片上下文: {source_context_full}")
    hermes_lines.append(f"用户选择摘要:\n{content_md}")
    hermes_lines.append(
        "结构化交互数据:\n" + json.dumps(hermes_action, ensure_ascii=False)
    )
    hermes_text = "\n\n".join(hermes_lines)

    interaction_meta: dict[str, Any] = {
        "card_id": action.get("card_id"),
        "message_id": action.get("message_id"),
        "feed_item_id": action.get("feed_item_id"),
        "action_id": action.get("action_id"),
        "action_label": action_label,
        "card_title": card_title,
        "context_summary": context_summary,
        "summary": content_md,
        "choices": choices,
        "fields": fields,
        "payload": raw_payload,
    }
    return content_md, hermes_text, interaction_meta
