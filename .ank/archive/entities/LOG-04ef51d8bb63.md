---
id: LOG-04ef51d8bb63
type: log
title: "Follow-up defect: unload/handoff hung forever when a consumer was frozen. Mechanism now bounded:"
created: 2027-01-01T03:07:59Z
author: josh@methyl-bazzite
scope:
  - features/hm-llamaswap/home.nix
  - tests/llamaswap.nix
  - tests/suite-ledger.txt
about: TASK-8435a5cc7fd5
seq: 3
schema: 4
version: 1
---

 mkServerUnit TimeoutStopSec 20->5; inferenceFlow wraps every stop in timeout 25, escalates to systemctl kill --signal=SIGKILL --kill-who=all, and continues past a unit that will not stop (stop_failed surfaces as exit 1; handoff refuses to run the command in that case). ADR-66d0 constraint holds (enumerate, stop, trap-restart, no hardcoded names); its body's abort-before-command becomes bounded-wait-and-continue for unload, and handoff keeps the refusal via the stop_failed guard.
