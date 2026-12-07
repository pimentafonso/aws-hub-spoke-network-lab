"""Checks on the Terraform source that plan cannot make: AWS rejects them only at apply."""

import re
from pathlib import Path

import pytest

INFRA = Path(__file__).resolve().parents[2] / "infra"

# EC2 accepts security group and rule descriptions from this set only. An
# apostrophe passes validate and plan, then fails the apply (M6, 7 Dec).
EC2_DESCRIPTION = re.compile(r"^[a-zA-Z0-9. _\-:/()#,@\[\]+=&;{}!$*]*$")
SG_TYPES = (
    "aws_security_group",
    "aws_vpc_security_group_ingress_rule",
    "aws_vpc_security_group_egress_rule",
)
RESOURCE = re.compile(r'^resource "([a-z0-9_]+)" "([^"]+)"')
DESCRIPTION = re.compile(r'^\s+description\s*=\s*"(.*)"\s*$')


def sg_descriptions():
    for path in sorted(INFRA.rglob("*.tf")):
        if ".terraform" in path.parts:
            continue
        kind = None
        for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if m := RESOURCE.match(line):
                kind = m.group(1)
            elif line.startswith("}"):
                kind = None
            elif kind in SG_TYPES and (m := DESCRIPTION.match(line)):
                yield f"{path.relative_to(INFRA)}:{n}", m.group(1)


def test_there_are_descriptions_to_check():
    assert len(list(sg_descriptions())) > 10


@pytest.mark.parametrize(("where", "text"), list(sg_descriptions()))
def test_security_group_descriptions_use_only_what_ec2_accepts(where, text):
    assert EC2_DESCRIPTION.match(text), f"{where}: {text!r}"
