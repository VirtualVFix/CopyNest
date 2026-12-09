"""Export portable presentation and plugin selections for the Linux manager."""
import json
from pathlib import Path
import tomllib

settings = tomllib.loads((Path.home() / ".codex/config.toml").read_text())
print('model = "gpt-6.2-astra"')
print('model_reasoning_effort = "medium"')
print('cli_auth_credentials_store = "file"')
print('[projects."/workspace/CopyNest/.copynest-sandbox"]')
print('trust_level = "trusted"')
print("[tui]")
for key in ("alternate_screen", "notifications", "notification_condition",
            "status_line", "status_line_use_colors"):
    if key in settings.get("tui", {}):
        print(f"{key} = {json.dumps(settings['tui'][key])}")
for plugin, config in sorted(settings.get("plugins", {}).items()):
    if isinstance(config.get("enabled"), bool):
        print(f"[plugins.{json.dumps(plugin)}]")
        print(f"enabled = {json.dumps(config['enabled'])}")
