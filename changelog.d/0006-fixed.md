### Fixed

- A dashboard with hundreds of cards renders in about a tenth of the time it
  took (#449). `gui --snapshot` escaped every value, classified every state and
  read each `.agent-result` through a `$(...)` per value and per key — about
  twenty forks a card — so on a phone the renderer was the largest term left
  once the phased read was fast. Each card's result file is now read once and
  every cell is filled with `printf`, which takes 217 cards from 16 s to 1.5 s
  and the progressive page from 43 traced forks a card to 1. The markup is
  byte for byte unchanged, progressive `data-field` cells included.

- A progressive render no longer forks twice a card for the hours cell (#463).
  Every row `sessions` prints carries that cell — the ledger's figure with its
  age label and the source it was drawn from — and it was a `$(...)` holding a
  second `$(hours_age_label ...)` for the label, so on a real tree, where every
  row has a ledger line, the `--json-lines --phases 1` read paid two process
  spawns a card and the progressive page paid them before its first paint.
  The cell and its label are now filled into variables, the way #449 took the
  per-field forks out of the renderer: a 60-row tree whose rows carry a brief,
  a launch log, a result and an hour record goes from 141 to 21 traced clones,
  and the markup, the `--json-lines` stream and the table are byte for byte
  unchanged.

