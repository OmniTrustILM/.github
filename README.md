# ILM Repository Defaults

This repository contains the default configuration for ILM repositories. These files are used to provide a consistent experience across all ILM repositories.

When different configuration is needed, it should be overridden in the repository itself.

## Reusable workflows

Workflows other ILM repositories call with `uses: OmniTrustILM/.github/.github/workflows/<file>@main`:

- `containers-test.yml`: build and scan a container image without pushing it
- `containers-build-and-push.yml`: build, scan, push and sign a container image
- `charts-test.yml`: lint, unit test and install Helm charts on a pull request. A chart with a release version that depends on a development version fails. Optional inputs: `install`, `unittest`, `image` (built from the repository Dockerfile and loaded into kind before the install), `umbrella-chart` (also check, lint and install this chart whenever any chart changes), `services-compose-file` (start services the charts need, such as a database, before the install), `pull-secret-name` and `pull-secret-server` (create an image pull secret for charts that reference one; it holds placeholder credentials unless the caller maps the secrets `PULL_SECRET_USERNAME` and `PULL_SECRET_PASSWORD`)
- `charts-umbrella-render.yml`: run the render tests of the umbrella chart in `helm-charts` with the chart of the calling repository (input `chart`) in place of the published one. The umbrella comes from `main`, or from the pull request that a line `Depends-On: OmniTrustILM/helm-charts#<number>` in the description names. It needs no secrets
- `connector-conformance.yml`: run the `connector-check` image on a connector repository and report its findings in the job summary and as annotations. Inputs: `rules-version` and `check-version` (required), `check-image`, `mode` (`report`, the default, never fails on findings; `enforce` fails when there is an error finding), `connector-compose-file` (by default `.github/connector-conformance.compose.yaml`: a Docker Compose file that builds and starts the connector, with what it needs, such as a database; when the repository has it, the job also compares the descriptor with the running connector) and `connector-url` (where the running connector answers, `http://127.0.0.1:8080` with a Compose file). A tool or usage error always fails the job
- `charts-publish.yml`: publish and sign the changed Helm charts to an OCI registry. Optional input `umbrella-chart` names a chart under `chart-dirs` that packages copies of the repository's other charts, such as `charts/ilm` with `chart-dirs: charts`: a change to any chart publishes it too, always last, when its own version fits the push. Optional input `publish-umbrella` publishes only the development version of that chart, although no chart changed: for a manual run on the default branch, after a chart from another repository changed. A branch run publishes only on the default branch and fails on any other. A tag push fails when a changed chart has another version than the tag, or when a chart it would publish depends on a development version
