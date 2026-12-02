---
paths: src/compositor/**
---
- `layout.jai` must stay free of wlroots imports. It's the pure model that `tests/run.jai` tests. Put wlroots glue in `server.jai`, `view.jai` and `output.jai`.
- Every `listen()` needs a matching `unlisten_all` in the owner's destroy path.
- After any change to the model, call `arrange(output)` and then `ipc_broadcast_state()`. Never move scene nodes directly from command handlers.
- Animation goes through `anim.jai`, which uses frame-clock-driven springs and tweens and respects `config.animations` and `slowmo`.
