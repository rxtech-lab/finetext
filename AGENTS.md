# FineText workspace isolation

For app demos, screenshots and UI verification, launch a separate build of the FineText executable with `-FineTextDemo` for samples or `-FineTextEmptyWorkspace` for a blank session. Use a distinct bundle identifier for the verification build. Confirm the sidebar shows “Demo session” before editing anything.

A normal launch opens the user's persistent workspace. Do not reuse or quit their running app for verification. Keep sample data creation confined to disposable stores. Run `python3 scripts/test-studio.py` to check launch isolation and persisted deletions.
