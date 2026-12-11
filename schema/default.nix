{
  bundle = {
    kind = "network-realization-bundle";
    revision = "network-realization/v1";
    required = [
      "kind"
      "schemaRevision"
      "bundleIdentity"
      "requestScope"
      "sources"
      "network"
      "protectedReferences"
      "provenance"
      "coverageIdentity"
    ];
    # Upstream coverage is delivered as a coverage identity bound to the
    # canonical artifact identity, plus the declared invariants that reproduce
    # it. The expanded per-path enumeration (`upstreamCoverage`) remains
    # accepted for fixtures and diagnostics but is no longer required: the
    # artifact's own `network` content determines it.
    optional = [
      "coverageInvariants"
      "upstreamCoverage"
      "upstreamCoverageIdentity"
      "canonical"
    ];
    # `canonical` is the bundle's platform-neutral network content: the
    # producer's canonical collections, published where a renderer can consume
    # them without reaching into `network.data` (which is the control-plane
    # artifact with a validation wrapper around it, i.e. the plain CPM).
    #
    # WHY THIS IS A SCHEMA FIELD
    # -------------------------
    # RR_RAW_CPM_INPUT forbids a renderer taking network semantics from the
    # plain control-plane model. Until this field existed, "consume the
    # validated bundle" and "consume the CPM" were the same operation, so every
    # renderer that worked did so by reading `controlPlaneEnvelope` -- and the
    # ones that refused to (network-renderer-openconfig) rendered nothing.
    #
    # The collections are a closed set, named exactly as the producer publishes
    # them, and every entry must be a list or an attribute set. A renderer maps
    # these; it may not synthesize a member, and it may not read the model to
    # fill a gap.
    #
    # This list is checked in both directions by
    # tests/FS-167-HDS-010-SDS-010-SMS-010-canonical-set-drift.sh against a live
    # producer evaluation, because neither direction is visible from inside one
    # repository:
    #   - naming a collection the producer never emits is dead contract (it is
    #     how a rename becomes a half-rename);
    #   - omitting one the producer emits makes validateCanonical reject the
    #     bundle with NR_SCHEMA_SHAPE_INVALID, so no renderer ever sees it.
    #
    # Last reconciled against
    # network-control-plane-model@1357f20 over every network-labs example: the
    # producer publishes exactly these eight. `canonicalNebula` and
    # `canonicalWireGuard` were removed here because nothing publishes them --
    # overlay material rides `canonicalOverlays`, and per-provider carriage is a
    # renderer mapping of that record, not a separate collection.
    #
    # canonicalPolicyRules IS in this set (FS-310-HDS-040-SDS-010-SMS-101).
    # `CanonicalRoutes` carried destinations and tables; nothing carried the
    # ordered rule set that selects a table, so every renderer built it -- and
    # those lines decided which policy exists. network-control-plane-model now
    # publishes the plan (`src/cpm/canonical-policy-rules.nix`), the renderer
    # maps it one-to-one instead of constructing it, and this name is what admits
    # it through the projection. The producer change and this one land together:
    # an emitted collection the set omits is dropped at the projection, and the
    # renderer then fails closed on a target that carries policy scope.
    #
    # canonicalFirewallRules IS in this set (FS-310-HDS-010-SDS-010-SMS-110).
    # The renderer decided which rules exist (`firewall/policy/**`, 15 modules,
    # 1 992 LOC): access/core/selector policy, NAT, service NAT, relation pairs.
    # A rule whose address is only known at runtime -- dynamic public IPv4/IPv6 --
    # must stay expressible, so the collection carries `runtimeAddressSets` and a
    # rule may name one instead of an address. network-control-plane-model now
    # publishes the rule set, and the schema change that admits it lands with
    # that producer change.
    #
    # This list is checked in both directions by
    # tests/FS-167-HDS-010-SDS-010-SMS-010-canonical-set-drift.sh against a live
    # producer evaluation. A name the producer never emits is dead contract; a
    # producer collection this list omits is rejected with
    # NR_SCHEMA_SHAPE_INVALID, so no renderer ever sees it.
    canonicalCollections = [
      "canonicalFirewallRules"
      "canonicalForwarding"
      "canonicalInterfaces"
      "canonicalOverlays"
      "canonicalPolicyRules"
      "canonicalRoutes"
      "canonicalRuntimeTargets"
      "canonicalSites"
    ];

    # HOW A RENDERER GETS THEM
    # ------------------------
    # The collections above are what a renderer maps, and the gate strips every
    # name that would hand it the plain control-plane model instead
    # (network-realization-model `validateRendererInput` withdraws
    # `controlPlaneEnvelope`, `semanticModel`, `semanticArtifact`).
    #
    # A renderer module still needs a shape, not a flat bag: it reads
    # `model.data.<enterprise>.<site>.runtimeTargets`,
    # `model.canonicalSites.byEnterprise`, `model.forwardingModel`. Each renderer
    # that obeyed the gate therefore built that envelope itself, differently and
    # lossily -- network-renderer-nixos' copy dropped `canonicalSites`, so its own
    # firewall lookup could not find the site record the bundle carried.
    #
    # So the envelope is part of this contract, produced once, by the model:
    #
    #   (network-realization-model.lib.validateRendererInput { bundle = ...; })
    #     .structuralView
    #
    # Its `model` carries `data` and every name in `canonicalCollections` above,
    # and nothing else: the view is a projection of this closed set, so it cannot
    # carry a collection the schema does not name, and it cannot carry the raw
    # model. A renderer that needs a fact the view does not publish must get it
    # added here first -- which is the review this list exists to force.
    rendererView = {
      revision = "network-bundle-renderer-view/v1";
      producer = "network-realization-model";
      function = "validateRendererInput.structuralView";
      envelope = "model";
      collections = [
        "canonicalFirewallRules"
        "canonicalForwarding"
        "canonicalInterfaces"
        "canonicalOverlays"
        "canonicalPolicyRules"
        "canonicalRoutes"
        "canonicalRuntimeTargets"
        "canonicalSites"
      ];
      # FS-310-HDS-040-SDS-010-SMS-101: the policy plan is published here so a
      # renderer maps `model.canonicalPolicyRules` from the same envelope as the
      # rest of the collections, instead of reconstructing the slice from
      # `network.data`. A collection the schema does not name cannot appear in
      # this list -- the view is built from it -- which is the coupling that keeps
      # the closed set and the renderer's reachable facts the same set.
      policyRulesEnvelope = "model.canonicalPolicyRules";
    };
  };

  # FS-320-HDS-050-SDS-010-SMS-010: the attachment surface record, defined ONCE.
  #
  # A renderer is a shim: it carries the name the model gave it and binds that surface. It
  # must not decide what a surface record is -- but both renderers had started to, each
  # with its own copy of the class list and its own field checks, which is the same
  # knowledge in two places and the exact shape of drift this schema exists to prevent.
  #
  # The record is three fields and no more:
  #
  #   surfaceClass     physical | external-bridge | internal-bridge
  #   surfaceRef       the surface to bind, carried through unchanged
  #   surfaceRefSource where that name came from, so the binding is auditable
  #
  # `lib.validateAttachmentSurface` enforces it with the same diagnostic codes the rest of
  # this schema uses, and producers are expected to call it before the record reaches a
  # renderer. A renderer that still checks the shape is doing boundary defence, not
  # deciding the contract.
  # WHAT MAKES TWO RECORDS "THE SAME RECORD", per canonical collection.
  #
  # A duplicate is two records with one identity, and the only thing a layer may differ on
  # is which fields make up that identity. Keeping the keys here means a renderer, the
  # producer and a test all ask the same question instead of each inventing a key -- the
  # failure mode this fleet has already paid for twice: `canonicalRoutes` deduped with
  # `interface` in the key published one authority per carrier, and each renderer then had
  # its own idea of a duplicate.
  #
  # Consumers: lib.duplicateRows / lib.assertNoDuplicates take one of these lists as `keyOf`.
  canonicalIdentities = {
    canonicalRoutes = [
      "target"
      "family"
      "dst"
      "gateway"
      "tableId"
      "metric"
    ];
    canonicalInterfaces = [
      "target"
      "name"
    ];
    canonicalOverlays = [ "name" ];
    canonicalRuntimeTargets = [ "target" ];
    canonicalSites = [
      "enterprise"
      "site"
    ];
    canonicalForwarding = [
      "target"
      "relation"
    ];
  };

  # THE ROLES A RUNTIME TARGET HOLDS, AS A SET.
  #
  # A target is not always one thing. A node that terminates an overlay is also a
  # core; a router that forwards for a tenant is also a policy point. The scalar
  # `role` the producer used to publish could state exactly one of those, so a
  # co-located function had to be expressed by picking a winner -- and whichever
  # function lost its name stopped being addressable by the layers that key on it
  # (renderer role selection, policy defaults, host-facing classification).
  #
  # This record makes co-location expressible instead of forcing a choice:
  #
  #   roles = {
  #     primary = "core";                 # the role the node is modelled AS
  #     holds = [ "core" "overlay-terminator" ];   # every role it holds
  #   }
  #
  # `holds` is the authority. It is set-valued, sorted and unique, and it always
  # contains `primary`, so a consumer that needs one name reads `primary` and a
  # consumer that must know everything it holds reads `holds`. `primary` is not a
  # fallback for a missing `holds` -- a target that publishes one without the
  # other is invalid, because that is how a scalar sneaks back in.
  runtimeTargetRoles = {
    revision = "network-runtime-target-roles/v1";
    owningItem = "FS-267-HDS-010-SDS-010-SMS-010";
    field = "roles";
    primaryField = "primary";
    holdsField = "holds";
    # Sorted, unique, non-empty, and `primary` is a member.
    invariants = [
      "holds-sorted"
      "holds-unique"
      "holds-non-empty"
      "primary-in-holds"
    ];
    # The producer may not publish the bare scalar any more: a consumer that
    # reads `role` would silently see only one of the held roles.
    forbiddenLegacyFields = [ "role" ];
  };

  attachmentSurface = {
    revision = "network-attachment-surface/v1";
    owningItem = "FS-320-HDS-050-SDS-010-SMS-010";
    surfaceClasses = [
      "physical"
      "external-bridge"
      "internal-bridge"
    ];
    fields = [
      "surfaceClass"
      "surfaceRef"
      "surfaceRefSource"
    ];
    # A raw kernel interface name is not a surface: seeing one means the model's naming was
    # replaced by a runtime detail upstream, and binding it would hide that.
    collapsedSurfaceRefPattern = "^eth[0-9]+$";
  };

  platformBinding = {
    kind = "network-platform-binding-bundle";
    revision = "network-platform-binding/v1";
    allowedCategories = [
      "interfaceIdentity"
      "deployment"
      "secretDelivery"
      "lifecycle"
      "backend"
    ];

    # Category shapes.
    #
    # Naming a category in `allowedCategories` without saying what it may contain
    # left the binding bundle carrying an untyped bag: a renderer that needs a
    # deployment fact (which host an endpoint lives on, which bridge it attaches
    # to) had nowhere to read it FROM, so it reached into the plain CPM instead
    # and RR_RAW_CPM_INPUT failed fleet-wide -- measured on
    # network-renderer-access-endpoint-nixos, whose `endpointAssignment` (bridge,
    # runtimeAddressAssignments) is a deployment fact with no canonical home.
    #
    # A shape here says only WHERE a fact may live and under which name. It does
    # not define what the values mean: the values remain the producer's, and a
    # renderer still may not infer or reconstruct them.
    categories = {
      # Where deployment places canonical objects on a target.
      # Entries are dotted keys (`deployment.<field>[.<subfield>]`), the
      # convention examples/valid-platform-binding.nix already uses
      # (`deployment.hosts.router = "fixture-host"`). The allowed list names the
      # top-level facts under `deployment`; anything after the fact name is the
      # producer's own structure.
      # HOW canonical interfaces are named on the target.
      #
      # A renderer must join every canonical record to the interface that installs it, and
      # it cannot do that from the published names: IFNAMSIZ is 15 characters while the
      # producer publishes `downstream-clients` (18), `downstream-unlock` (17) and
      # `downstream-vlan2` (16), so the renderer abbreviates them (`down-clients`,
      # `down-unlock`, `down-vlan2`) and the vocabularies diverge exactly on the lanes that
      # matter. Measured on the neon HAT: the policy container carries the short names, the
      # bundle the long ones, and every lookup keyed by the producer's name misses.
      #
      # `assignments` is the renderer's own binding -- canonical interface name to the
      # device it was realized as. Binding an object to target mechanics is what a platform
      # binding is FOR (FS-310-HDS-040-SDS-010-SMS-100); deriving the name from topology is
      # what the row forbids.
      interfaceIdentity = {
        allowed = [
          "assignments"
        ];
      };

      deployment = {
        allowed = [
          # Per-endpoint placement: the bridge an endpoint attaches to and the
          # addresses assigned at runtime. Deployment mechanics, not network
          # semantics -- the addresses themselves come from the canonical
          # collections.
          "endpointAssignment"
          # Per-host facts, mirroring the CPM's
          # deployment.hosts.<host>.bridgeNetworks and .uplinks.
          "hosts"
          # The explicit VM guest-NIC set for a target, keyed by host:
          # `deployment.vmTargets.<host> = { explicitNicSet; expectedNicCount; nics; }`
          # (FS-982-HDS-010-SDS-010-SMS-130).
          #
          # Without a named shape here the fact had nowhere legitimate to live, so
          # a producer that needed to emit a NIC's identity wrote it somewhere the
          # schema did not govern -- exactly the hole the comment above describes
          # for `endpointAssignment`. The concrete cost was a VM whose QEMU NICs
          # carry no stable MAC: the renderer emitted a NIC with no `mac=`, the
          # host patched the address in with an `ip link set` oneshot after boot,
          # and every layer reported success. Naming the fact is what lets the
          # stable-identity requirement below be enforced instead of bypassed.
          "vmTargets"
          # The host bridge each container interface attaches to, for a
          # container-hosted target that has no VM NICs: `containerTargets.<host>`.
          "containerTargets"
        ];
      };
    };

    required = [
      "kind"
      "schemaRevision"
      "bindingIdentity"
      "bundleIdentity"
      "target"
      "requestScope"
      "categories"
      "provenance"
    ];
    allowedTopLevel = [
      "kind"
      "schemaRevision"
      "bindingIdentity"
      "bundleIdentity"
      "target"
      "requestScope"
      "categories"
      "provenance"
      "validation"
    ];
  };
}
