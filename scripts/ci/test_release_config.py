import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest


HERE = Path(__file__).resolve().parent
check_schema = runpy.run_path(str(HERE / "validate-cloud-schema.py"))["check_schema"]


class ReleaseConfigTests(unittest.TestCase):
    def test_public_client_in_clean_checkout_and_overrides(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "scripts").mkdir()
            script = shutil.copy(HERE.parent / "oauth-config.py", root / "scripts")
            key = "FLOWCY_OAUTH_CLIENT_ID"
            env = os.environ.copy()
            env.pop(key, None)

            def generate():
                subprocess.run([sys.executable, script], env=env, check=True)
                return (root / "Generated/OAuth.xcconfig").read_text().strip()

            default = generate()
            self.assertRegex(default, rf"^{key} = client_[a-z0-9]+$")
            (root / ".env").write_text(f"{key}=\nOTHER_SECRET=private\n")
            env[key] = ""
            self.assertEqual(generate(), default)
            (root / ".env").write_text(f'{key}="local"\nOTHER_SECRET=private\n')
            self.assertEqual(generate(), f"{key} = local")
            env[key] = "ci"
            self.assertEqual(generate(), f"{key} = ci")

    def test_missing_production_folder_schema(self):
        schema = """
            RECORD TYPE CD_ContentDraft (CD_id STRING, CD_folderID STRING);
            RECORD TYPE CD_DraftFolder (
                CD_id STRING, CD_name STRING, CD_createdAt TIMESTAMP, CD_updatedAt TIMESTAMP
            );
            RECORD TYPE CD_DraftImage (CD_id STRING);
            RECORD TYPE CD_DraftVersion (CD_id STRING);
            RECORD TYPE CD_Workflow (CD_id STRING);
            RECORD TYPE CD_WorkflowVersion (CD_id STRING);
        """
        check_schema(schema)
        with self.assertRaisesRegex(SystemExit, "CD_ContentDraft.CD_folderID"):
            check_schema(schema.replace("CD_folderID", "CD_folderIDOld"))
        with self.assertRaisesRegex(SystemExit, "CD_DraftFolder"):
            check_schema(schema.replace("CD_DraftFolder", "CD_Other"))
        with self.assertRaisesRegex(SystemExit, "CD_DraftFolder.CD_id"):
            check_schema(schema.replace("CD_id STRING, CD_name", "CD_name"))


if __name__ == "__main__":
    unittest.main()
