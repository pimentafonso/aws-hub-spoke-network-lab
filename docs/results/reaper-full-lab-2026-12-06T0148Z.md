# Reaper: a full lab left to it, 6 December 2026

The rerun of M5's safety-net test, after the two gaps it found were fixed
([reaper-targeted-2026-11-24T0249Z](reaper-targeted-2026-11-24T0249Z.md)).
The lab was deployed with `bash scripts/lab.sh deploy 1`, so every resource
carried `ExpiresAt` 2026-12-06T01:48:07Z, and nobody destroyed it. A watcher
ran `src/reaper/handler.py --list` about once a minute; the reaper's
CloudWatch log gives its side. The deployed reaper and its policies matched
the repository (`scripts/account.sh plan` showed no change to either).

| Time (UTC) | Billable resources | Event |
|---|---|---|
| 01:04:58 | 29 | watcher starts: 2 Elastic IPs, 5 flow logs, 6 instances, 1 NLB, 1 NAT Gateway, 3 TGW VPC attachments, 6 volumes, 4 VPC endpoints, 1 VPN connection |
| 01:45:33 | 29 | scheduled reaper run, before expiry: nothing to delete |
| 01:48:07 | 29 | expiry |
| 02:00:33 | 29 | first reaper run after expiry starts |
| 02:00:44 | 22 | NLB, flow logs and VPN connection gone |
| 02:01:47 | 3 | three VPC endpoints still deleting |
| 02:03:09 | | reaper returns: 23 deleted, 8 passes, nothing remaining |
| 02:03:54 | 0 | 15.8 min after expiry, 3.4 min after the run started |
| 02:04:43 | 0 | `lab.sh destroy` removes the 268 free resources left in state |
| 02:07:30 | 0 | destroy's own check: 0 billable lab resources |

All 29 billable resources went in one invocation. The 6 volumes went with
their instances, so the reaper deleted 23 itself. Its one error,
`InvalidVolume.NotFound`, was a volume that had already gone with its
instance when the reaper reached it. The NLB behind the PrivateLink endpoint
service and the router's Elastic IP, the two M5 left behind, were deleted
in the first minute.

Most of the 15.8 minutes was waiting for the schedule: the run before expiry
was at 01:45:33, so the next was 12.4 min after it. Deleting took 2.6 min.

Reaper output (account ID removed):

```json
{"deleted": [{"kind": "vpn-connection", "id": "vpn-0c998fca2737143bb", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "vpc-endpoint", "id": "vpce-0bcc410d532cc914e", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "vpc-endpoint", "id": "vpce-00c1ca4fc63ea44cd", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "vpc-endpoint", "id": "vpce-010da17dc23e79593", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "vpc-endpoint", "id": "vpce-0f56edfc9765c6a00", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "load-balancer", "id": "arn:aws:elasticloadbalancing:eu-west-1:<acct>:loadbalancer/net/nwlab-spoke-a/ab0ac37876378084", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "nat-gateway", "id": "nat-0ebfd73c541e809df", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "tgw-vpc-attachment", "id": "tgw-attach-0341cdd3b35bb5624", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "tgw-vpc-attachment", "id": "tgw-attach-069c90d28086cb847", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "tgw-vpc-attachment", "id": "tgw-attach-06df4989a2c6ab656", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "flow-log", "id": "fl-0f7fae4f8831e7e34", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "flow-log", "id": "fl-095e9ce4c49cd79a8", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "flow-log", "id": "fl-0662bd9ce1e6b5eec", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "flow-log", "id": "fl-055f124d81fefc68f", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "flow-log", "id": "fl-04d207c632abf0ecc", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "instance", "id": "i-0458cc4a992ece6ea", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "instance", "id": "i-0e276d4df93dd5ed1", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "instance", "id": "i-0591dda6bcbee0c2b", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "instance", "id": "i-09c8f7813599a4701", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "instance", "id": "i-0155e9e83749d53e3", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "instance", "id": "i-0eb96fc8d8d020af6", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "elastic-ip", "id": "eipalloc-01147eb8298c1bf2b", "reason": "expired at 2026-12-06T01:48:07Z"}, {"kind": "elastic-ip", "id": "eipalloc-00e73f472e3d67c34", "reason": "expired at 2026-12-06T01:48:07Z"}], "remaining": [], "errors": {"vol-0dbfa1d161fa3d5e7": "InvalidVolume.NotFound"}, "passes": 8, "dry_run": false}
```
