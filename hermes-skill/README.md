# Talaria and Hermes

Talaria automatically mounts its tools on ACP session creation and load.
The channel and OpenUI rules are part of the tool description. No local skill
or changes to Hermes configuration are required for chat, wakeups or Feed.

## Optional standalone cron delivery

Only register a static MCP connection if an independent Hermes cron job needs
to deliver content directly outside Talaria sessions.

See `config.example.yaml` and merge into `~/.hermes/config.yaml` (prefer a
separate `TALARIA_MCP_TOKEN` to isolate `/mcp` from client management APIs):

```yaml
mcp_servers:
  talaria:
    url: "http://127.0.0.1:8765/mcp"
    headers:
      Authorization: "Bearer ${TALARIA_MCP_TOKEN}" # or ${TALARIA_TOKEN} if TALARIA_MCP_TOKEN is unset
    timeout: 120
```

Reload with `/reload mcp` or restart the gateway. Check authenticated tool
discovery in `GET /api/v1/profile` under `server.diagnostics.mcp`.

If you keep existing Hermes `cron` jobs and want their output delivered to Talaria
without rewriting their prompts, configure those jobs to call
`mcp__talaria__talaria_publish_feed` (preferred), or add a thin Gateway plugin
adapter that POSTs cron results to:

- `POST http://<talaria-server>:8765/api/v1/feed`
  with header `Authorization: Bearer <TALARIA_TOKEN>` and JSON body
  `{"title": "...", "summary": "...", "content_md": "...", "source_tag": "cron", "priority": "important"}`.

## Verification with MCP enabled

1. Start Talaria Server with `TALARIA_TOKEN`.
2. In Hermes, ask the agent to use `talaria_publish_feed` to publish a test briefing.
3. Check `GET /api/v1/feed` with the same bearer token; the card should appear and a `feed.created` event should be emitted.
4. Ask Hermes to call `talaria_send_message`; the message should appear in the main chat and trigger an event with `notify.level`.
