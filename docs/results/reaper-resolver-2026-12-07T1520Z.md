# Reaper: a Route 53 Resolver endpoint, 7 December 2026

M6 gives the reaper a new kind, the Resolver endpoint (docs/adr/0008). AWS
refuses to delete an outbound endpoint while a forwarding rule uses it, and a
rule while it is associated with a VPC; moto models both, but M5 showed that
moto is not AWS. So the order was tested against the real account before the
full lab relies on it.

The fixture, outside the lab: a throwaway VPC (no `Project` tag, cleaned up
by hand) with two subnets, an outbound endpoint and a forwarding rule on it,
both tagged `Project=aws-hub-spoke-network-lab` and
`ExpiresAt=2026-12-07T00:00:00Z`, and the rule associated with the VPC.

## First run: the endpoint stuck, still billed

| Time (UTC) | Event |
|---|---|
| 14:09 | reaper invoked (the CLI's read timeout retried it twice, so three runs overlapped) |
| 14:11 | association `DELETING` |
| 14:12:38 | a run returns: endpoint deleted, nothing remaining, no errors |
| 14:15 | rule gone; endpoint `ACTION_NEEDED`: "2 IP address(es) timed out deleting underlying VPC network interface" |
| 14:15:34 | scheduled run calls `DeleteResolverEndpoint` again; same result |

The order held, and every Resolver call was allowed. But CloudTrail showed
eight `ec2:DeleteNetworkInterface` calls refused, each made as the
`nwlab-reaper` role with source `aws-called-via-override.route53resolver.amazonaws.com`:
Route 53 Resolver deletes an endpoint's network interfaces with the caller's
own credentials. The reaper reported success because the delete call
succeeded; the endpoint, the lab's most expensive resource, stayed billed.
It was deleted by hand with the administrator profile, which took 15 s.

The fix: the reaper's policy and the boundary allow
`ec2:DeleteNetworkInterface` on the region's interfaces only when an AWS
service makes the call (`aws:ViaAWSService`). The interfaces carry no tags
to scope it by, and `aws:CalledVia` does not cover Route 53 Resolver. An
endpoint in `ACTION_NEEDED` is actionable, so the next run retries it.

## Second run, after the fix

The same fixture, rebuilt; one asynchronous invocation.

| Time (UTC) | Event |
|---|---|
| 15:20 | reaper invoked; association `DELETING` |
| 15:21:23 | association gone, rule deleted |
| 15:21:28 | reaper returns: endpoint deleted, 5 passes, no errors |
| 15:21:36 | endpoint `DELETING` |
| 15:23:01, 15:23:04 | `ec2:DeleteNetworkInterface` as `nwlab-reaper` via Route 53 Resolver: allowed |
| by 15:23:10 | endpoint gone, no network interfaces left in the VPC |

The two fixture endpoints ran about 0.4 hours together (14:05 to 14:24,
about 15:16 to 15:23), two addresses at $0.125/h each: roughly $0.11.
