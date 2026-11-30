---
description: Run the reviewer subagent on current working changes
argument-hint: "[focus or original request]"
---
Use the `subagent` tool with the `reviewer` agent to review the current uncommitted changes (`jj diff` if `.jj/` exists, otherwise `git diff`).
Focus/context: ${@:-Review all current changes for correctness, security bugs, scope drift, and unnecessary complexity.}
