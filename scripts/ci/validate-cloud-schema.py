"""Check the production CloudKit schema without reading or writing any records."""
import os
import re
import subprocess
import sys
from pathlib import Path


def check_schema(schema):
    # Check fields within their record type. Other records also have CD_id, etc.
    records = dict(re.findall(r'RECORD\s+TYPE\s+"?(CD_\w+)"?\s*\((.*?)\)\s*;', schema, re.S))
    required = {
        "CD_ContentDraft": ("CD_folderID",),
        "CD_DraftFolder": ("CD_id", "CD_name", "CD_createdAt", "CD_updatedAt"),
        "CD_DraftImage": (),
        "CD_DraftVersion": (),
        "CD_Workflow": (),
        "CD_WorkflowVersion": (),
    }
    missing = []
    for record, fields in required.items():
        if record not in records:
            missing.append(record)
            continue
        for field in fields:
            if not re.search(rf'\b{field}\b', records[record]):
                missing.append(f"{record}.{field}")
    if missing:
        raise SystemExit("Deploy FineText's CloudKit schema before releasing. Missing: " + ", ".join(missing))


if __name__ == "__main__":
    schema = Path(sys.argv[1]).read_text() if len(sys.argv) == 2 else subprocess.check_output([
        "xcrun", "cktool", "export-schema", "--team-id", os.environ.get("APPLE_TEAM_ID", "T7GYB573Y6"),
        "--container-id", "iCloud.app.rxlab.finetext", "--environment", "production",
    ], text=True)
    check_schema(schema)
    print("Production CloudKit schema includes FineText draft folders.")
