"""Generate only the public desktop OAuth settings. Never source the dotenv file."""
import os
from pathlib import Path

root = Path(__file__).resolve().parents[1]
keys = ("FLOWCY_OAUTH_CLIENT_ID",)
dotenv = root / ".env"
values = {}
if dotenv.exists():
    for line in dotenv.read_text().splitlines():
        key, _, value = line.partition("=")
        key = key.strip()
        if key in keys:
            value = value.strip()
            if value.startswith(("'", '"')) and value.endswith(value[0]):
                value = value[1:-1]
            values[key] = value

settings = []
for key in keys:
    value = os.environ.get(key, values.get(key, ""))
    if any(token in value for token in ("\n", "\r", "$(", "${", "//")):
        raise ValueError(f"Unsupported xcconfig characters in {key}")
    settings.append(f"{key} = {value}\n")

output = root / "Generated/OAuth.xcconfig"
output.parent.mkdir(exist_ok=True)
output.write_text("".join(settings))
