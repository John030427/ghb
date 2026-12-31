# Agent control channel

This branch backs a permanently open draft PR. Do not merge or close it.

- `.github/workflows/agent-dispatch.yml` (on `main`) posts one comment there per authorized task event; the dispatcher session is subscribed to that PR and wakes up.
- `state.json` records task status and hand-off notes. This repository is public: no secrets or private details here.
- Commits to this branch must contain `[skip ci]`; otherwise each state update runs CI and wakes the dispatcher.
