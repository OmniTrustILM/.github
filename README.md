# ILM Repository Defaults

This repository contains the default configuration for ILM repositories. These files are used to provide a consistent experience across all ILM repositories.

When different configuration is needed, it should be overridden in the repository itself.

## Reusable workflows

Workflows other ILM repositories call with `uses: OmniTrustILM/.github/.github/workflows/<file>@main`:

- `containers-test.yml`: build and scan a container image without pushing it
- `containers-build-and-push.yml`: build, scan, push and sign a container image
- `charts-test.yml`: lint, unit test and install Helm charts on a pull request. Optional inputs: `install`, `unittest`, `image` (built from the repository Dockerfile and loaded into kind before the install), `pull-secret-name` and `pull-secret-server` (create an image pull secret with placeholder credentials, for charts that reference one)
- `connector-conformance.yml`: run the `connector-check` image on a connector repository and report its findings in the job summary and as annotations. Inputs: `rules-version` and `check-version` (required), `check-image`, `mode` (`report`, the default, never fails on findings; `enforce` fails when there is an error finding) and `connector-url` (also check a running connector). A tool or usage error always fails the job
- `charts-publish.yml`: publish and sign the changed Helm charts to an OCI registry. Optional input `umbrella-chart` names a chart under `chart-dirs` that packages copies of the repository's other charts, such as `charts/ilm` with `chart-dirs: charts`: a change to any chart publishes it too, always last, when its own version fits the push
