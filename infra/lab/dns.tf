# -----------------------------------------------------------------------------
# Hybrid DNS with Route 53 Resolver endpoints (M6, docs/adr/0008).
#
#   aws.nwlab.internal     private hosted zone for the hub and both spokes:
#                          hub-svc, spoke-a and spoke-b. Not the consumer,
#                          which reaches spoke A only through PrivateLink.
#   onprem.nwlab.internal  served by unbound on the on-prem router: host and
#                          router (templates/vpn-router.sh).
#
# On-prem to AWS: the router's unbound forwards aws.nwlab.internal to the
# inbound endpoint in the hub, over the VPN.
# AWS to on-prem: a forwarding rule sends onprem.nwlab.internal to the router
# through the outbound endpoint in the hub. The rule is associated with the
# hub and spoke A, the VPCs that can reach on-prem. Spoke B cannot reach
# on-prem, so it does not get the rule either; the consumer gets neither.
#
# Both endpoints sit in the hub's private subnets, one address per zone (the
# minimum is two), at fixed addresses so the router's configuration can name
# them. The hub's test host has a fixed address too, so it can never take one
# of theirs first.
#
#   each endpoint address   $0.125/h, four of them: $0.50/h
#   the hosted zone         $0.50 a month, not charged if deleted within 12 h
#   queries                 $0.40 per million through the endpoints
# -----------------------------------------------------------------------------

locals {
  aws_zone    = "aws.nwlab.internal"
  onprem_zone = "onprem.nwlab.internal"

  # The VPCs that resolve the private zone, and those that forward on-prem's.
  zone_vpcs        = ["hub", "spoke-a", "spoke-b"]
  onprem_rule_vpcs = ["hub", "spoke-a"]

  # One address per hub private subnet (one per zone): .53 inbound, .54 outbound.
  hub_private_cidrs = module.vpc["hub"].subnet_ipv4_cidrs["private"]
  resolver_inbound_ips = [
    for cidr in local.hub_private_cidrs : cidrhost(cidr, 53)
  ]
  resolver_outbound_ips = [
    for cidr in local.hub_private_cidrs : cidrhost(cidr, 54)
  ]

  dns_port = 53
}

# --- the private hosted zone -----------------------------------------------------

resource "aws_route53_zone" "aws" {
  #checkov:skip=CKV2_AWS_38:DNSSEC signing does not apply to private hosted zones.
  #checkov:skip=CKV2_AWS_39:Query logging costs extra; the matrix records every lookup's result.
  name    = local.aws_zone
  comment = "nwlab: the lab's AWS hosts, for the hub, the spokes and on-prem"

  dynamic "vpc" {
    for_each = local.zone_vpcs
    content {
      vpc_id = module.vpc[vpc.value].id
    }
  }

  # The lab is destroyed after every session; the zone holds only its records.
  force_destroy = true
}

resource "aws_route53_record" "host" {
  for_each = toset(local.zone_vpcs)

  zone_id = aws_route53_zone.aws.zone_id
  name    = "${each.key == "hub" ? "hub-svc" : each.key}.${local.aws_zone}"
  type    = "A"
  ttl     = 60
  records = [aws_instance.host[each.key == "hub" ? "hub-svc" : each.key].private_ip]
}

# --- security groups -------------------------------------------------------------

resource "aws_security_group" "resolver_inbound" {
  name        = "nwlab-resolver-inbound"
  description = "Route 53 Resolver inbound endpoint: DNS from on-prem"
  vpc_id      = module.vpc["hub"].id
  tags        = { Name = "nwlab-resolver-inbound" }
}

resource "aws_vpc_security_group_ingress_rule" "resolver_inbound" {
  for_each = toset(["udp", "tcp"])

  security_group_id = aws_security_group.resolver_inbound.id
  description       = "DNS from on-prem (unbound on the router)"
  ip_protocol       = each.key
  from_port         = local.dns_port
  to_port           = local.dns_port
  cidr_ipv4         = local.vpcs.onprem.cidr
}

resource "aws_security_group" "resolver_outbound" {
  name        = "nwlab-resolver-outbound"
  description = "Route 53 Resolver outbound endpoint: DNS to on-prem"
  vpc_id      = module.vpc["hub"].id
  tags        = { Name = "nwlab-resolver-outbound" }
}

resource "aws_vpc_security_group_egress_rule" "resolver_outbound" {
  for_each = toset(["udp", "tcp"])

  security_group_id = aws_security_group.resolver_outbound.id
  description       = "DNS to the on-prem DNS server on the router"
  ip_protocol       = each.key
  from_port         = local.dns_port
  to_port           = local.dns_port
  cidr_ipv4         = "${aws_network_interface.router.private_ip}/32"
}

# --- the endpoints ----------------------------------------------------------------

resource "aws_route53_resolver_endpoint" "inbound" {
  name               = "nwlab-inbound"
  direction          = "INBOUND"
  security_group_ids = [aws_security_group.resolver_inbound.id]

  dynamic "ip_address" {
    for_each = local.resolver_inbound_ips
    content {
      subnet_id = module.vpc["hub"].subnet_ids["private"][ip_address.key]
      ip        = ip_address.value
    }
  }

  tags = { Name = "nwlab-inbound" }
}

resource "aws_route53_resolver_endpoint" "outbound" {
  name               = "nwlab-outbound"
  direction          = "OUTBOUND"
  security_group_ids = [aws_security_group.resolver_outbound.id]

  dynamic "ip_address" {
    for_each = local.resolver_outbound_ips
    content {
      subnet_id = module.vpc["hub"].subnet_ids["private"][ip_address.key]
      ip        = ip_address.value
    }
  }

  tags = { Name = "nwlab-outbound" }
}

# --- AWS to on-prem: the forwarding rule ----------------------------------------------

resource "aws_route53_resolver_rule" "onprem" {
  name                 = "nwlab-onprem"
  domain_name          = local.onprem_zone
  rule_type            = "FORWARD"
  resolver_endpoint_id = aws_route53_resolver_endpoint.outbound.id

  target_ip {
    ip   = aws_network_interface.router.private_ip
    port = local.dns_port
  }

  tags = { Name = "nwlab-onprem" }
}

resource "aws_route53_resolver_rule_association" "onprem" {
  for_each = toset(local.onprem_rule_vpcs)

  name             = "nwlab-onprem-${each.key}"
  resolver_rule_id = aws_route53_resolver_rule.onprem.id
  vpc_id           = module.vpc[each.key].id
}
