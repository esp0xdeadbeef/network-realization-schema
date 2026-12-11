# THE CONSUMED-PATH DECLARATION FOR network-realization-schema.
#
# FS-172-HDS-020-SDS-010-SMS-010: "every canonical JSON pointer a repository reads
# is declared, and every declared pointer is actually read". The audit is
# `tests/FS-172-HDS-020-SDS-010-SMS-010-boundary-manifest.sh`; it runs both
# directions in one execution, so an undeclared read and a dead grant are each a
# red job.
#
# THIS REPOSITORY IS THE VALIDATOR, SO ITS INPUT IS THE VALIDATED BUNDLE.
# FS-173-HDS-010-SDS-010-SMS-050 names the canonical collections as this
# repository's consumed interface, and the closed set in `schema/default.nix`
# (`bundle.canonicalCollections`) is the set that admits them. Each collection is
# read by name in `lib/boundary/canonical-input.nix`, the one production reader, so
# the declaration below is a review of what this validator may read rather than a
# copy of a dynamic access. FS-167-HDS-010-SDS-010-SMS-010 requires the coverage
# accounting to be recomputable "from the bundle's own network content", which is
# the `network.data` entry below.
#
# canonicalPolicyRules IS declared (FS-310-HDS-040-SDS-010-SMS-101) and
# canonicalFirewallRules IS declared (FS-310-HDS-010-SDS-010-SMS-110): the
# producer publishes both, the closed set admits both, and
# `lib/boundary/canonical-input.nix` reads both by name. A declaration for a
# collection the schema rejects would be a dead grant.
#
# Entries are EXACT dotted pointers with the FS row that grants each one, e.g.
#
#   { pointer = "canonicalInterfaces.identity.name"; fs = "FS-310-HDS-040-SDS-010-SMS-100"; }
#
# A wildcard, a bracket, a prefix or a bare section name is not a declaration and
# fails as BOUNDARY_CONTRACT_WIDENED. Adding a path to silence the audit is a lie
# about the boundary: a path no FS row grants may not be declared at all.
[
  # FS-173-HDS-010-SDS-010-SMS-050: the schema accepts one canonical realization
  # bundle and validates its canonical collections against both the closed
  # collection set and the collection shape. Each pointer below is one collection
  # the closed set admits; a collection outside the set is still refused with
  # NR_SCHEMA_SHAPE_INVALID, and the collection's content is not policed here --
  # content-level claims belong to the consumer that fails closed on a missing
  # field.
  {
    pointer = "canonical.canonicalFirewallRules";
    fs = "FS-310-HDS-010-SDS-010-SMS-110";
    why = "the published firewall rule set, including the runtime-deferred address sets; the schema validates its presence and shape, it does not decide which traffic is admitted";
  }
  {
    pointer = "canonical.canonicalForwarding";
    fs = "FS-173-HDS-010-SDS-010-SMS-050";
    why = "the published forwarding collection; the schema validates its presence and shape, it does not re-derive forwarding meaning";
  }
  {
    pointer = "canonical.canonicalInterfaces";
    fs = "FS-173-HDS-010-SDS-010-SMS-050";
    why = "the published canonical interface collection; the schema validates its presence and shape, it does not map an interface";
  }
  {
    pointer = "canonical.canonicalOverlays";
    fs = "FS-173-HDS-010-SDS-010-SMS-050";
    why = "the published overlay collection; the schema validates its presence and shape, it does not select an overlay";
  }
  {
    pointer = "canonical.canonicalPolicyRules";
    fs = "FS-310-HDS-040-SDS-010-SMS-101";
    why = "the published ordered policy rule plan; the schema validates its presence and shape, it does not decide which table an ingress selects";
  }
  {
    pointer = "canonical.canonicalRoutes";
    fs = "FS-173-HDS-010-SDS-010-SMS-050";
    why = "the published route collection; the schema validates its presence and shape, it does not choose reachability";
  }
  {
    pointer = "canonical.canonicalRuntimeTargets";
    fs = "FS-173-HDS-010-SDS-010-SMS-050";
    why = "the published runtime-target collection; the schema validates its presence and shape and checks the role record the targets publish";
  }
  {
    pointer = "canonical.canonicalSites";
    fs = "FS-173-HDS-010-SDS-010-SMS-050";
    why = "the published site collection; the schema validates its presence and shape, it does not name or scope a site";
  }

  # FS-167-HDS-010-SDS-010-SMS-010: the coverage accounting is verified by
  # recomputation from the bundle's own network content. The validator reads that
  # content to recompute the accounting and to reject invented enterprise or site
  # entries; it never repairs the content.
  {
    pointer = "network.data";
    fs = "FS-167-HDS-010-SDS-010-SMS-010";
    why = "the producer's model carried verbatim in the bundle; the schema recomputes the coverage accounting from it and validates its enterprise/site shape";
  }
]
