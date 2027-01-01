"""Executed only by the bound Hermes interpreter, with a minimal environment."""
import asyncio
import contextlib
import json
import os
import sys
from pathlib import Path


def main():
    if "TALARIA_ROOT" in os.environ:
        sys.path[:0] = [os.environ.pop("TALARIA_ROOT"), os.environ.pop("TALARIA_SITE")]
    import hermes_cli
    # Editable installs expose packages without all top-level modules.
    sys.path.insert(0, str(Path(hermes_cli.__file__).resolve().parents[1]))
    from hermes_constants import get_hermes_home
    from hermes_cli.config import get_config_path, is_managed, load_config

    home = Path(os.environ["HERMES_HOME"])
    if is_managed() or get_hermes_home() != home or get_config_path().resolve() != home.resolve() / "config.yaml":
        raise ValueError

    def read():
        model = load_config()["model"]
        return model["provider"] + ":" + model["default"]

    change = json.load(sys.stdin)
    if change and "module" in change:
        sys.path.insert(0, str(Path(__file__).parent))
        from local_modules import dispatch
        return dispatch(change)
    from hermes_cli.web_models import ModelAssignment
    from hermes_cli.web_routers.models import set_model_assignment
    if change:
        if change["previous"] != read():
            raise ValueError
        provider, model = change["value"].split(":", 1)
        result = asyncio.run(set_model_assignment(ModelAssignment(
            scope="main", provider=provider, model=model)))
        if not result.get("ok") or read() != change["value"]:
            raise ValueError
    return read()


if __name__ == "__main__":
    with contextlib.redirect_stdout(sys.stderr):
        value = main()
    print(json.dumps(value))
