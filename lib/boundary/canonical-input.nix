# THE ONE PRODUCTION READER OF THE VALIDATED BUNDLE'S CANONICAL SECTION.
#
# FS-172-HDS-020-SDS-010-SMS-010 (predicate `BND-PATH-DECL-BASE`): "every canonical
# path read is declared; every declared path is read (no dead grants)". The
# declaration is `boundary/consumed-paths.nix`; the audit is
# `tests/FS-172-HDS-020-SDS-010-SMS-010-boundary-manifest.sh`.
#
# FS-173-HDS-010-SDS-010-SMS-050 names the canonical collections as this
# repository's consumed interface, and `schema/default.nix`
# (`bundle.canonicalCollections`) is the closed set that admits them. The path
# audit is a static approximation and a `canonical.${name}` access is invisible to
# it, so every collection in the closed set is read HERE, by name: one
# `canonical.<field>` access per declared pointer. `validateCanonical` still
# rejects a collection the closed set does not name; this reader only names the
# collections the schema admits. A collection the bundle does not carry reads as
# `null`, which is the absent value and not a default -- nothing here supplies
# network meaning.
{ canonical }:
{
  # FS-310-HDS-010-SDS-010-SMS-110: the firewall rule set, including the
  # runtime-deferred address sets. Read here by name, like every other collection
  # in the closed set, so the path audit sees the read and
  # `boundary/consumed-paths.nix` declares it.
  canonicalFirewallRules = canonical.canonicalFirewallRules or null;
  canonicalForwarding = canonical.canonicalForwarding or null;
  canonicalInterfaces = canonical.canonicalInterfaces or null;
  canonicalOverlays = canonical.canonicalOverlays or null;
  # FS-310-HDS-040-SDS-010-SMS-101: the ordered policy rule plan. Read here by
  # name, like every other collection in the closed set, so the path audit sees
  # the read and `boundary/consumed-paths.nix` declares it.
  canonicalPolicyRules = canonical.canonicalPolicyRules or null;
  canonicalRoutes = canonical.canonicalRoutes or null;
  canonicalRuntimeTargets = canonical.canonicalRuntimeTargets or null;
  canonicalSites = canonical.canonicalSites or null;
}
