# Migrate an existing proxy deployment

Run old and new nodes in parallel. Move clients to the new nodes for one full
day. If they work, retain the new client configuration and withdraw the old
subscription entries. If they fail, restore the saved client configuration.

Legacy `.env` files and existing `/etc` configurations are not imported or
rewritten by this release. The CLI stops before modifying those stacks. A new
runtime directory on the same host is not sufficient isolation: the container
names and listener ports would still conflict. Use a separate server.

1. Save the existing client configuration and private server recovery material.
   Include subscription source, secret backups, node identities, certificates,
   Compose files and mounted configurations; do not put these in public Git.
2. Install the selected components on the new server. Verify each new Reality,
   Hysteria2 or Trojan endpoint from a real client, and confirm the expected
   public egress for each dedicated upstream. A successful direct upstream
   curl does not prove the Reality entry and routing work.
3. Add the new subscription entries while keeping old entries and credentials.
   Explicitly update group filters to admit the new names. Keep dedicated AI
   groups fail-closed and keep ordinary web traffic on ordinary exits.
4. Save the active client/profile selection, then switch clients to the new
   nodes. Record the switch time. Test home and remote access, DNS, uploads,
   streaming and the applications the exit serves; observe for 24 hours.
5. On failure, restore the saved client configuration and verify the old exit.
   Leave the new installation available for diagnosis; do not reset routers,
   rotate old identities or delete old recovery material.
6. After a successful day, make the new client configuration permanent and
   remove old subscription entries. Fetch the generated subscriptions again
   and verify every profile still has the intended usable group members.

Removing a subscription node does not delete its server. Inventory other host
roles, including SSH jump paths, tunnels, automation and scheduled jobs, before
retiring infrastructure. Server termination is a separate explicit action.

For an existing v2 stack, the installer preserves names and credentials and
uses the managed runtime paths. If an old path is detected, stop and reconcile
it instead of forcing a rewrite. Candidate Xray configuration is tested before
replacing the live file; this does not replace end-to-end acceptance or provide
a full rollback of every host installation step.
