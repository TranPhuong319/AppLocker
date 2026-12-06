# Git Commit Style & Operational Safety Guidelines

## Operational Safety: No Unsolicited Commits or Pushes

- **Strict Prohibition on Unsolicited Commits & Pushes**:
  - Agents MUST NEVER execute `git commit`, `git push`, or modify branches/tags unless EXPLICITLY instructed by the user (e.g. "commit these changes", "push code to repo").
  - Autonomous workflows (implementing features, refactoring, fixing bugs, creating/updating agent rules or configurations) must NEVER trigger commits proactively.
  - All workspace modifications remain in working tree status for user review until an explicit commit command is provided.

---

## Git Commit Style

Always follow this commit message format and guidelines when explicitly asked to make commits:

### Commit Types (Choose 1)
- `feat(scope)`: User-facing new feature (since last stable release)
- `fix(scope)`: User-facing bug fix (for a bug present in a released version)
- `perf(scope)`: User-facing performance improvement
- `chore(scope)`: Internal maintenance, license/notices, rules, build/tooling
- `refactor(scope)`: Code structure or internal fixes on unreleased work (no user-facing change)
- `ci(scope)`: Workflow / GitHub Actions
- `docs(scope)`: Documentation only
- `test(scope)`: Tests only

### Format
```
<type>(<scope>): <user-facing summary>

<developer-facing details>
```

### Rules
- **Subject**: Written in plain English from the end user's perspective (what improved for them), used directly for the Sparkle changelog.
- **Body**: For the developer, explaining what changed and why.
- **No Code or Internal Jargon in Subject**: Ban class/function names AND internal architecture terms (`XPC`, `IPC`, `CDHash`, `audit token`, `launchd`, `watchdog`, `HIG`, `handover`) from the subject line — move them to the Body.
- **Strict Changelog Gate**: Only `feat`, `fix`, and `perf` appear in the Sparkle changelog. Never tag internal/legal/cleanup commits as `fix` (use `chore` or `docs`).
- **No Unreleased Fix Chains**: When fixing an issue introduced by an unreleased commit on the same `release/*` branch, prefer amending/squashing or tagging as `refactor`/`chore` rather than emitting extra `fix(...)` changelog entries.
