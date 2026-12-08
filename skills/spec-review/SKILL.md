---
name: spec-review
description: Use when a spec, plan, or design doc needs an independent review, on its own or against its implementation
argument-hint: "[doc-path] [implementation-path]"
---

# Spec Review

Review a doc with `castor:spec-reviewer`, then hand the report to the human.

## Resolve the target

Arguments: `$ARGUMENTS`

- No arguments: use the doc in play or the obvious candidate. Ask if it is ambiguous.
- One argument: that doc, plus its target package.
- Two arguments: the doc, plus the implementation.

## Dispatch

Dispatch `castor:spec-reviewer` once, in the foreground. Why: a parent that dispatches in the background returns before its children finish.

- The prompt is the absolute paths of the doc(s) and, when given, the implementation or target package, plus `review both` when there are two docs, and nothing else. The agent reads CLAUDE.md itself. Why: a summary biases the reviewer toward the writer's view.

## Report

- Relay the report in full. Why: the agent's output isn't shown to the human otherwise.
- Do not act on the findings. Why: they are recommendations, not a work order.
