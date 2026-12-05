# ychrome site-lore has moved

The per-site browser lore left this repo on 2026-09-05: it now lives in a
separate private notes store, outside this repository. Point the `lore.py`
tool at that store with its `SKILL_DIR` environment override.

    python3 <notes-store>/lore.py get <domain>
    python3 <notes-store>/lore.py log <domain> WORKS --slug <slug> --body-file <f>

Same lore.py, same entry format. Git history in this public repo still carries
the old copies.
