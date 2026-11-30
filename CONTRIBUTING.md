
# Contributing Guidelines

## In short

Fork the repository, make your change with tests and documentation, and open a pull request.
If you are new to CSI, read the [CSI specification](https://github.com/container-storage-interface/spec/blob/master/spec.md)
and the [CSI driver development guide](https://kubernetes-csi.github.io/docs/developing.html) first.

## Make a change

1. Fork the repository and create a branch.
2. Make the change. Add or update unit tests, and update the documentation in `docs/`, the charts and `README.md`.
3. Build and test locally. Run `make help` to list the build and test targets of the Makefile.
4. Test the driver on a Kubernetes cluster when the change affects its behaviour.
   For a feature that the automated tests do not cover, describe your manual test in the pull request.
5. Format the code and run the linters.
6. Open a pull request with a clear description, and link the related issues.
7. Answer the review comments. After the merge, the change ships in the next release.

## Report a problem

Open an issue with the driver version, the Kubernetes version and the steps that cause the problem.
Attach the data that [Troubleshooting](./docs/Troubleshooting.md) asks for. Remove tokens and addresses first.
Report security problems as [SECURITY.md](./SECURITY.md) describes, not in a public issue.
