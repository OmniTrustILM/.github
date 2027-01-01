# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Repository Is

This is the **OmniTrustILM `.github` repository** — the organization-wide default configuration repo for the OmniTrustILM GitHub organization. It contains no application code. Everything here is automatically inherited by all repos in the org unless overridden locally.

## Repository Purpose and Contents

- **Issue templates** (`.github/ISSUE_TEMPLATE/`): Bug, Feature, Epic, Release, Task, QA, Documentation, Vulnerability — each with structured YAML forms
- **Labels** (`templates/labels.yml`): Canonical label definitions synced to all org repos via the label-sync workflow
- **Label sync workflow** (`.github/workflows/label-sync.yml`): Uses a GitHub App token to push labels from `templates/labels.yml` to every non-archived repo in the org
- **Project triage rules** (`config/project-triage-rules.yml`): Staleness thresholds, required/recommended fields per issue type, and consistency rules consumed by external triage automation
- **Release notes template** (`templates/release.yml`): Auto-generated changelog categories mapped to labels; synced to `.github/release.yml` in every org repo by the release-yml-sync workflow
- **Release.yml sync workflow** (`.github/workflows/release-yml-sync.yml`): Manually-dispatched workflow that opens PRs in target repos to adopt the shared `templates/release.yml`
- **Renovate config** (`renovate.json`): Inherited dependency update settings
- **Community health files**: CONTRIBUTING.md, CODE_OF_CONDUCT.md, SECURITY.md, SUPPORT.md, FUNDING.yml
- **Org profile** (`profile/README.md`): Org landing page at github.com/OmniTrustILM — uses dark/light responsive logo from the `ilm` repo via raw GitHub URLs, curated key repos table, and links to docs/community

## Key Conventions

### Directory Layout

- `templates/` — files synced OUT to every org repo
  - `templates/labels.yml`, `templates/release.yml` — propagated via sync workflows
  - `templates/caller-workflows/` — caller workflow files that land in each repo's `.github/workflows/` to invoke the composite actions below
- `config/` — files consumed HERE or by external automation (triage rules; `repo-domains.yml`, consumed by the repo-template-sync workflow to render per-repo CODEOWNERS; and `template-sets.yml`, which lists the repos that receive each `templates/sets/<set>/` directory)
- `.github/workflows/` — GitHub Actions workflows that run in THIS repo (required path)
- `.github/actions/` — composite actions consumed by caller workflows in other org repos (and by this repo's own reusable container workflows); each action is a directory with `action.yml` + its shell script
- `.github/scripts/` — bash scripts called by workflows in this repo (label-sync, project-health-report, release-yml-sync, repo-template-sync, sonar)
- `.github/ISSUE_TEMPLATE/` — issue forms (required path)
- `.claude/skills/` — org-wide Claude Code skills: three for managing Project #5 (`create-issue`, `project-triage`, `epic-breakdown`) plus `pr-hygiene`, which reviews a code diff and touches no issues or project fields. Tracked and reviewed here; each skill's `cache/` contents are gitignored (only `cache/.gitignore` is committed). See [`.claude/skills/README.md`](.claude/skills/README.md). The local superpowers planning workspace under `docs/superpowers/` is gitignored and never committed.

### Claude Code skills (`.claude/skills/`)
- **create-issue** — natural-language → well-formed Bug/Feature/Task/Documentation/QA issue, added to Project #5 and linked under the active `Bugs x.y.z` cycle in `ilm` (bugs only; other types only on request).
- **project-triage** — Project #5 health report (field gaps, staleness, consistency) with optional per-finding auto-fixes; reads `config/project-triage-rules.yml`.
- **epic-breakdown** — requirement → planned Epic + sub-issues (preflight / breakdown / reconcile modes); the sanctioned writer of Complexity/Estimate.
- **pr-hygiene** — pre-merge comment and log hygiene over the lines a PR adds; proposes before/after edits, applies only on confirm. Not a Project #5 skill: it reads a git diff, and it is run from a clone of the *reviewed* repo rather than from this one.

House style: `SKILL.md` is orchestration prose only; deterministic `gh`/GraphQL/parsing lives in scripts; every mutation is gated behind human approval (methodics §10). CI lints `.claude/skills/**/*.sh` with ShellCheck and runs any `*.test.sh` suite. The runtime-discovered gitignored `cache/` and the `read:project`/`project` scopes apply to the Project #5 skills; `pr-hygiene` needs only `repo` and reads a git diff, so it has neither.

### Issue Types and Their Constraints (from `config/project-triage-rules.yml`)
- **Bug**: requires `severity`. Recommended: module, priority, version, estimate, assignee.
- **Feature**: requires `acceptance_criteria`. Recommended: module, priority, version, estimate, assignee.
- **Epic**: requires `user_story`, `use_cases`, `acceptance_criteria`. Once past Planning status, also requires `complexity`, `estimate`, `start_date`, `end_date`. Epics without sub-issues or without a QA sub-issue are flagged.
- **Release**: requires `version`. Past Planning: requires `start_date`, `end_date`.

### Labels
Labels are the source of truth for release note categorization. The label set in `templates/labels.yml` is synced org-wide. When adding/changing labels, edit `templates/labels.yml` — the workflow propagates changes automatically on push to `main`.

### Commit Format
Imperative mood, capitalized, max 50-char summary, blank second line, optional body wrapped at 72 chars. Include a `Link:` line referencing the GitHub issue.

### Branching
GitHub flow — feature branches from `main`, merged back via pull requests.

### Versioning
Semantic Versioning (semver.org).

## Workflows and actions

All automation uses a GitHub App (`ILM_PROJECT_BOT_APP_ID` / `ILM_PROJECT_BOT_PRIVATE_KEY` secrets) for authentication.

### Workflows that run in THIS repo

Sync / template distribution:

- **Label Sync** (`.github/workflows/label-sync.yml`) — push to `main` on `templates/labels.yml` changes, or manual. Syncs labels to all non-archived org repos.
- **Release.yml Sync** (`.github/workflows/release-yml-sync.yml`) — manual dispatch. Opens PRs in target repos to adopt `templates/release.yml`. Useful for release.yml-only hotfixes.
- **Repo Template Sync** (`.github/workflows/repo-template-sync.yml`) — manual dispatch. Orchestrator that aligns each target repo with `templates/release.yml`, `templates/caller-workflows/*.yml`, and a per-repo `.github/CODEOWNERS` rendered from `config/repo-domains.yml`, and the files of each template set (`config/template-sets.yml`, sources under `templates/sets/`) for the repos that set lists, opening a single PR per repo with up to four commits (skipping tasks with no drift). Template sets only add or update files and never touch a repo they do not list.

Reporting and CI:

- **Project Health Report** (`.github/workflows/project-health-report.yml`) — weekly Monday 05:00 UTC, or manual. Generates a Markdown report of missing-field errors and staleness warnings.
- **ShellCheck** (`.github/workflows/shellcheck.yml`) — on every PR. Lints all bash.
- **Action tests** (`.github/workflows/action-tests.yml`) — on every PR and every push to `main`. Runs every `*.test.sh` suite under `.github/actions/**`, `.github/scripts/**`, and `.claude/skills/**` (e.g. the `resolve-trivy-config` resolver, repo-template-sync's `render-codeowners` tests, and `pr-hygiene`'s target resolver) so a regression that silently weakened the vuln gate, mis-assigned CODEOWNERS, or broke a skill's output contract can't ship uncaught.
- **Sonar self** (`.github/workflows/sonar_self.yml`) — after each Action tests run. Analyses this repository with the reusable Sonar workflow; `sonar.yml` is that reusable workflow itself, hence the other file name. Python under `.claude/` is not analysed, because Sonar's Python analysis leaves out hidden folders.

Reusable workflows (called by other org repos' caller workflows):

- **Test Docker image** (`.github/workflows/containers-test.yml`) and **Build & push** (`.github/workflows/containers-build-and-push.yml`) — build per-arch images and scan them with Trivy. The vulnerability gate enforces a single org-default policy bundled at `.github/actions/resolve-trivy-config/trivy.yaml` (fails on CRITICAL + HIGH OS/library vulns and leaked secrets). Under the locked default, a repo-local `.trivyignore` is neutralized so it cannot silently suppress findings. A repo may fully replace the policy with its own `trivy-config` file only by passing `allow-trivy-config-override: true` (default `false`); the choice is resolved by the `resolve-trivy-config` action. This override is **self-service** — it is set in the consuming repo's own caller workflow and reviewed there, not centrally gated in this repo — so with override enabled a repo owns its policy (including its own `.trivyignore`) entirely. Vulnerabilities only warn in branch and pull request builds, with a findings table in the job summary, and such a build still publishes and signs its images, such as `develop-latest`; every other build, such as a tag push or a ref the resolver does not recognize, fails on them. Any other finding, such as a leaked secret, and a scan that cannot run fail every build. A caller that grants `checks: write` also gets the verdict as a check run on the scanned commit: success, action required (a yellow triangle) when vulnerabilities only warn, or failure. GitHub counts an action-required check as not successful, but nothing requires it, so nothing is blocked.

  `containers-build-and-push.yml` also accepts `additional-images` — extra repository paths in the same registry, one per line — to publish a single build under several paths. The build and the Trivy scan still run once against `image`; the manifest job creates that same content-addressed manifest under every path, so all of them resolve to one digest that was scanned and signed exactly once. Tags, per-arch cosign signatures and the README go to every path. Prefer this over a second caller job for one build under several paths: calling the workflow twice rebuilds the image and yields a *different* digest per path.

  Both workflows also accept `artifact-namespace`. Artifact names are scoped to the caller's *run*, not to the call, so a caller that invokes either workflow more than once in a single run — a matrix over `uses:`, one row per image variant — must pass a distinct namespace per call; without it the second call publishes a wrong image under a correct-looking tag. The namespace is joined to the artifact name by a reserved `~` it may not itself contain. The default is empty, which keeps the historical unprefixed names for every single-call caller. Note that a matrix over `containers-test.yml` also renames its job contexts (`test / Build amd64` becomes `test (<row>) / Build amd64`), which breaks any ruleset pinning them.

  Both workflows also accept `read-token-repositories`, for a build that reads private repositories such as a private Go module. Each build job then mints a read-only GitHub App token for those repositories, and the build gets it as the BuildKit secret `read-token-secret-id` names. `read-token-owner` names the repositories' owner when it differs from the caller's. The caller maps the App's credentials onto `READ_TOKEN_APP_ID` and `READ_TOKEN_APP_PRIVATE_KEY` explicitly, because `secrets: inherit` passes each secret under its own name. The workflow mints the token because a calling job runs only the called workflow. An opted-in build caches only the final image's layers, so a build stage that fetched the private source stays out of the Actions cache. It fails on a fork pull request whenever GitHub withholds the secrets there, and it refuses `ref`, which may name a fork's code.

- **Connector release** (`.github/workflows/connector-release.yml`) — called by a connector repository on `release: published` and on dispatch with a `tag`; the caller example is in the workflow's header. It checks out its scripts (`.github/scripts/connector-release/`, each with a `*.test.sh` suite) from this repository at `main`. A repository that is not public may target `catalog: public` only when the public catalog's `consent.yaml` lists it. It retries `release-manifest` while the artifacts or signatures are missing (exit code 2) up to `timeout-minutes`, then opens one pull request per release in `OmniTrustILM/connector-catalog` or `connector-catalog-private` as the `ilm-catalog-publisher` app (`CATALOG_APP_ID` / `CATALOG_APP_PRIVATE_KEY`); a rerun opens none, and a release already merged with other content fails. With `installer`, it first publishes the release files, checked against `SHA256SUMS`, as one signed OCI artifact in `installer-repository` and records the blob address of the installer; the caller then runs it after its build job, not on the release event.

- **Sonar** (`.github/workflows/sonar.yml`) — called by a repository on `workflow_run`, after its CI; the caller and handoff examples are in the workflow's header. Analyses `main` and pull requests, forks included, with SonarCloud and reports the check `SonarQube Analysis` with the organization's Sonar GitHub App, which shows as running meanwhile and links to the run. With `after-job`, a run that failed is analysed as well when the job of that name succeeded. The analysed tree and the files the CI hands over with the `sonar-inputs` action are data: with the default `scanner: cli` the workflow runs nothing of a fork's code. SonarCloud's analysis of dependencies is off for forks; for the repository's own code the project's setting decides. The caller grants `id-token: write`, for which SonarCloud gives a short-lived token of the project bound to the repository; no token is stored. The settings come from the repository's `sonar-project.properties`, for a fork from the default branch; the workflow's own settings win. C# (`scanner: dotnet`) is different: the workflow builds the analysed code, so its MSBuild targets run, on Linux in a container without secrets, on other runners on the runner itself and only for the repository's own code; the settings come from `SonarQube.Analysis.xml`. Its scripts (`.github/scripts/sonar/`, with `*.test.sh` suites) come from the workflow's own commit, and `workflow-rules.test.sh` there checks the workflow file itself.

### Composite actions (consumed by caller workflows in target repos)

Each action lives under `.github/actions/<name>/` (directory containing `action.yml` + its shell script). Target repos invoke them via caller workflows deployed by Repo Template Sync. Pinned to moving tags `issue-automation-v1` and `release-automation-v1`.

Issue lifecycle (called from `issue-automation.yml` on `issues.opened`/`issues.reopened`):

- **auto-add-to-project** — adds issue to Project #5, sets initial Status (Bug → Analysis, else → Planning).
- **auto-set-fields-from-form** — parses structured form data (Severity, Module, Version Number) and applies project field values. Vulnerability defaults included.
- **version-propagation** — if the new issue has a parent, copies empty Version/Module fields from parent to child. Uses an org-wide token because the parent may live in a different repo.
- **epic-scaffold** — a newly opened product Epic (type Epic, no `tech-epic` label, not a release collector) gets its two standard sub-issues: the `Analysis, breakdown, estimations` Task in the Epic's repo and the `Doc: <Epic title>` Task (label `documentation`) in the documentation repo, both assigned to the Epic's assignees and born as sub-issues so version-propagation fills their Version/Module. Idempotent. Uses the org-wide token (the documentation repo differs from the Epic's). Has a `scaffold.test.sh` suite over its decision helpers.
- **reopen-tracking** — posts audit comment and clears the Reopen Reason field.

Release (called from `release-automation.yml` on `release.published`):

- **post-release-stamping** — stamps Version on closed Done issues in the releasing repo. Skips prereleases.

Internal to this repo's reusable container workflows (not distributed to target repos; pinned `@main`):

- **resolve-trivy-config** — picks which Trivy config the scan gate enforces: the bundled org default, or a repo override when `allow-trivy-config-override` is `true`. Bundles the default policy at `resolve-trivy-config/trivy.yaml`; under the default it also neutralizes any repo-local `.trivyignore`. Also outputs `gate-mode` from the ref (`enforce` for tag builds and unrecognized refs, `warn` for branch and pull request builds). Has a `resolve.test.sh` suite run by the Action tests workflow.
- **trivy-gate-verdict** — runs after the gate step: lists its findings in the job summary and their counts in the log, then in warn mode warns on vulnerabilities and fails on any other finding. In enforce mode it only reports, because the gate step's own exit code decides; when that step failed, it adds one error annotation with the counts. With that permission it also publishes its verdict as a check run named after the gate, through `gh api`, on the pull request's head when that was scanned or else the checked-out commit; a rescan replaces it under the same name. Without the permission, or on a fork, it notes the skip and carries on; any other API failure adds a warning annotation with the HTTP status or exit code. Never reads a secret's matched text, and keeps report values out of the log and inside code spans in the summary, so report content cannot inject workflow commands or markdown. Has a `verdict.test.sh` suite run by the Action tests workflow.

Called directly from the CI workflow of a repository that uses the Sonar workflow (pinned `@main`):

- **sonar-inputs** — hands over the files the analysis needs, such as coverage and lint reports, as an artifact named `sonar-input*` that keeps their repository paths. Every pattern in `paths` must match a file. Has a `collect.test.sh` suite run by the Action tests workflow.

## External References

- Website: https://www.omnitrust.com
- Platform docs: https://docs.otilm.com
- Discussions: https://github.com/orgs/OmniTrustILM/discussions
- Contact: ilm@omnitrust.com
- Org name for API calls and authorization checks: `OmniTrustILM`
