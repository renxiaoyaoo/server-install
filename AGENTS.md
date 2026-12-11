# Project guide

Ubuntu Bash/Python proxy installer, Docker Compose templates, optional
subscription adapter. Standard-library Python only; no dependency installation
is needed for unit tests.

- Core: `server-install`, `lib/`, `steps/`, `config/`, `compose/`.
- Optional integration: `adapters/`; instance-specific settings stay private.
- Run syntax checks for each shell file individually, Python compilation and
  `python3 -m unittest discover -s tests -v`; CI also checks Compose and Xray.
- Tests use fake credentials and temporary state. Never run installation tests
  against the local live proxy or automatically rewrite legacy installations.
- Preserve identities on repeat runs. Test candidate Xray config before replacing
  the live file. Keep descriptors, runtime state and credentials out of Git.
- Real-server verification and a client handshake are separate from syntax tests.
  Report their scope and any missing checks accurately.
