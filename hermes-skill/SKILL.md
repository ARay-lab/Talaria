# Talaria skill migration

Talaria Server now supplies the channel skill through HTTP `instructions` on
every turn. No manual installation of this file is needed. The versioned rules
live in [channel_skill.py](../server/src/talaria_server/channel_skill.py).

If an older `talaria` skill is installed, review it for conflicting rules.
The server reports potential conflicts in `server.diagnostics.warnings` and
leaves Hermes files untouched.

For external cron delivery or HTTP sessions that need Talaria tools, register
the MCP server once using [config.example.yaml](config.example.yaml) without a
`tools.include` allowlist. See [setup and verification](README.md).
