"""Generate only the public desktop OAuth settings. Never source the dotenv file."""
import os
from pathlib import Path

root = Path(__file__).resolve().parents[1]
# Public native client registered for finetext://oauth-callback. Clean release
# checkouts have no .env, and a copied .env.example has an empty override.
defaults = {"FLOWCY_OAUTH_CLIENT_ID": "client_de18d5f7d1a8485e9f874728912385a3"}
dotenv = root / ".env"
values = {}
if dotenv.exists():
    for line in dotenv.read_text().splitlines():
        key, _, value = line.partition("=")
        key = key.strip()
        if key in defaults:
            value = value.strip()
            if value.startswith(("'", '"')) and value.endswith(value[0]):
                value = value[1:-1]
            values[key] = value

settings = []
for key, default in defaults.items():
    value = os.environ.get(key, "").strip() or values.get(key, "").strip() or default
    if any(token in value for token in ("\n", "\r", "$(", "${", "//")):
        raise ValueError(f"Unsupported xcconfig characters in {key}")
    settings.append(f"{key} = {value}\n")

output = root / "Generated/OAuth.xcconfig"
output.parent.mkdir(exist_ok=True)
output.write_text("".join(settings))
