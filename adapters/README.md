# Optional subscription adapters

The core installs, verifies and removes server components and writes private
`node-NAME.json` descriptors. It has no subscription domain, repository path,
cloud account or AI routing policy.

`server-install publish` forwards arguments to the executable named by
`SERVER_INSTALL_PUBLISH_ADAPTER`. A private wrapper may select its own repository
and credentials. Adapters run on the publishing host, not necessarily the server.
They are not copied into the installed runtime by `self_install`.

## Existing constant.js subscriptions

`sub.py` is an opt-in adapter for repositories exposing the existing
`buildProxies` and protocol builder functions in `constant.js`. It is not a
universal subscription format. Use an explicit private checkout:

```bash
python3 adapters/sub.py jp-high --server example-ssh-alias --sub-repo /path/to/private-sub
```

By default this prepares `nodes.generated.js` and the integration in
`constant.js`; it does not change cloud secrets or push. Review and preserve the
prepared changes with Git. Run again from a clean tree with `--push` to allow
secret updates and Git publication. The adapter requires the target's
`scripts/build-all.mjs`, `node --test`, and Wrangler for this mode. A deployment
pipeline may run after push; there is no implicit `wrangler deploy`.

Set `SUBSCRIPTION_URL` privately or pass `--verify-url` for the final subscription
probe. A missing node blocks acceptance even if the Git push succeeded. The
adapter does not update group filters, route policies or remote-client profiles.
The owning private instance must test those before switching traffic.

Each node has its own secret namespace, including its Reality short ID. Local
descriptors are read from `PROXY_STACK_DIR` (default `~/proxy-stack`); an explicit
`--server` always reads that server, ignoring a stale local descriptor. Remote
fetch currently uses the default `~/proxy-stack` layout. Downloaded temporary
descriptors are removed after parsing.
