# Linux remote sessions: the Qt app as origin and viewer

Status: plan, 2026-12-14, on master `66178869`.
The owner chose ssh (an IP is an ssh destination, so a wifi address works as is) and both halves at once.
elis-server is expected to go later, so the Qt app answers as a Mac origin (`headless` absent), not as a server.

## Milestones

1. Origin, terminal attach: today's unmodified Mac viewer lists and attaches the Qt app's Live sessions.
   - `zmx.list` from `ZmxInventory.join` over every window's pane claims (closed windows read from their files),
     with the `endpoint` header; `zmx.tree` derived from it through `RemoteTreeMerger.candidates`.
   - The C++ `elisctl` sends `zmx` to the Swift helper with `--socket`, so `--json`, `--` operands, exit codes
     and `zmx present`'s stdio bridge are the Mac's.
2. Viewer: the Qt app attaches another host's session (a Mac, another Qt app).
   - `zmx.tree <host>` and `zmx.attach <host> <id>` run ssh on a worker (`deferJob`), the row is created on the GUI
     thread, each pane runs `RemoteSession.attachPaneCommand` with a claiming lead registered under the local pane.
   - The row carries `remoteHost` (read back in `tree`), is not saved, and shows a lost link until a probe succeeds.
   - File ▸ Attach Remote… reads `remotes.conf` and picks with the existing palette.
3. Presentation (`zmx.present`) on both sides: status, context, notify, HUD and layout follow the row.
   Needs Swift's main executor drained under Qt's loop first; until then the tree omits `presentation`.
4. Remote windows (`catalog.subscribe`): needed once elis-server is removed; not in this change.

## Testing

Two isolated instances on short `/tmp` state directories, and an `ssh` shim first on the viewer's PATH that runs
the remote command locally against the origin's state directory. Real wifi from a Mac is the owner's check.
