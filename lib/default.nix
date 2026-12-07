let
  schema = import ../schema/default.nix;
  paths = import ./paths.nix;
  # FS-172-HDS-020-SDS-010-SMS-010: the one production reader of the validated
  # bundle's canonical section. Every `canonical.<collection>` access the schema
  # performs is spelled here, so `boundary/consumed-paths.nix` names exactly the
  # paths this validator reads and the path audit can see each one.
  canonicalInput = import ./boundary/canonical-input.nix;

  isNonEmptyString = value: builtins.isString value && value != "";

  fail =
    code: path: detail:
    throw "${code}: ${path}: ${detail}";

  requireAttrs =
    code: path: value:
    if builtins.isAttrs value then value else fail code path "expected attribute set";

  requireList =
    code: path: value:
    if builtins.isList value then value else fail code path "expected list";

  requireString =
    code: path: value:
    if isNonEmptyString value then value else fail code path "expected non-empty string";

  requireEqual =
    code: path: expected: observed:
    if expected == observed then
      observed
    else
      fail code path "expected ${builtins.toJSON expected}, observed ${builtins.toJSON observed}";

  # FS-320-HDS-050-SDS-010-SMS-010 -- the ONE implementation of the attachment surface
  # record. Producers call this before the record reaches a renderer; a renderer that calls
  # it too is defending its boundary, not deciding the contract.
  attachmentSurfaceContract = (import ../schema/default.nix).attachmentSurface;

  validateAttachmentSurface =
    path: value:
    let
      contract = attachmentSurfaceContract;
      attrs = requireAttrs "E_ATTACHMENT_SURFACE_RECORD" path value;
      unknown = builtins.filter (name: !(builtins.elem name contract.fields)) (
        builtins.attrNames attrs
      );
      surfaceClass = attrs.surfaceClass or null;
      surfaceRef = attrs.surfaceRef or null;
    in
    if unknown != [ ] then
      fail "E_ATTACHMENT_SURFACE_FIELD" path "unknown field(s) ${builtins.toJSON unknown}"
    else if !(builtins.elem surfaceClass contract.surfaceClasses) then
      fail "E_ATTACHMENT_SURFACE_CLASS" path
        (builtins.toJSON surfaceClass + " is not one of " + builtins.toJSON contract.surfaceClasses)
    else if !(isNonEmptyString surfaceRef) then
      fail "E_ATTACHMENT_SURFACE_REF" path "surfaceRef must be a non-empty string"
    else if builtins.match contract.collapsedSurfaceRefPattern surfaceRef != null then
      fail "E_ATTACHMENT_SURFACE_COLLAPSED" path
        ("surfaceRef " + builtins.toJSON surfaceRef + " is a runtime interface name, not a declared surface")
    else if !(isNonEmptyString (attrs.surfaceRefSource or null)) then
      fail "E_ATTACHMENT_SURFACE_SOURCE" path "surfaceRefSource must be a non-empty string"
    else
      { inherit (attrs) surfaceClass surfaceRef surfaceRefSource; };

  # NO DUPLICATE RECORDS, CHECKED THE SAME WAY AT EVERY LAYER.
  #
  # A duplicate is two records with the same identity. Which fields form the identity is the
  # only thing a layer may differ on, so the identity is a parameter here rather than a
  # per-layer reimplementation:
  #
  #   duplicateRows  keyOf rows   -> [ { key = <identity>; count = <n>; } ] for every key seen
  #                                  more than once, sorted by key so the report is stable
  #   assertNoDuplicates path keyOf rows
  #                               -> rows, or a throw naming the duplicated identities
  #
  # `keyOf` returns a list of values; it is compared by canonical JSON so mixed types and
  # nulls are fine. Ordering of the input never affects the answer.
  duplicateRows =
    keyOf: rows:
    let
      keyed = builtins.groupBy (row: builtins.toJSON (keyOf row)) rows;
      duplicated = builtins.filter (key: builtins.length keyed.${key} > 1) (
        builtins.attrNames keyed
      );
    in
    map (key: {
      key = key;
      count = builtins.length keyed.${key};
    }) (builtins.sort (a: b: a < b) duplicated);

  assertNoDuplicates =
    path: keyOf: rows:
    let
      dupes = duplicateRows keyOf rows;
    in
    if dupes == [ ] then
      rows
    else
      fail "E_DUPLICATE_RECORD" path (
        "duplicate identities (count>1): " + builtins.toJSON dupes
      );

  forceAll = value: builtins.deepSeq value true;

  uniqueStrings =
    values:
    let
      attrs = builtins.listToAttrs (
        map (value: {
          name = value;
          value = true;
        }) values
      );
    in
    builtins.length values == builtins.length (builtins.attrNames attrs);

  startsWithSlash = value: isNonEmptyString value && builtins.substring 0 1 value == "/";

  containsForbiddenProtectedField =
    value:
    if builtins.isAttrs value then
      builtins.any (
        name:
        builtins.elem name [
          "value"
          "material"
          "plaintext"
          "cleartext"
        ]
        || containsForbiddenProtectedField value.${name}
      ) (builtins.attrNames value)
    else if builtins.isList value then
      builtins.any containsForbiddenProtectedField value
    else
      false;

  containsBindingAuthority =
    value:
    if builtins.isAttrs value then
      builtins.any (
        name:
        builtins.elem name [
          "networkAuthority"
          "firewallAuthority"
          "routingAuthority"
          "dnsAuthority"
          "natAuthority"
          "trustAuthority"
          "publicEgressAuthority"
        ]
        || containsBindingAuthority value.${name}
      ) (builtins.attrNames value)
    else if builtins.isList value then
      builtins.any containsBindingAuthority value
    else
      false;

  schemaMetadata = schema // {
    canonicalSerialization = "builtins.toJSON";
    identityAlgorithm = "sha256";
    pathFormat = "json-pointer";
  };

  schemaSetIdentity = builtins.hashString "sha256" (builtins.toJSON schemaMetadata);

  bundleIdentityPayload =
    bundle:
    builtins.removeAttrs bundle [
      "bundleIdentity"
      "validation"
    ];

  bindingIdentityPayload =
    binding:
    builtins.removeAttrs binding [
      "bindingIdentity"
      "validation"
    ];

  computeBundleIdentity =
    bundle: builtins.hashString "sha256" (builtins.toJSON (bundleIdentityPayload bundle));

  computeBindingIdentity =
    binding: builtins.hashString "sha256" (builtins.toJSON (bindingIdentityPayload binding));

  validateProtectedReferences =
    references:
    let
      refs = requireList "NR_SCHEMA_SHAPE_INVALID" "/protectedReferences" references;
      validateOne =
        index: reference:
        let
          path = "/protectedReferences/${toString index}";
          attrs = requireAttrs "NR_SCHEMA_SHAPE_INVALID" path reference;
          ref = requireString "NR_SCHEMA_SHAPE_INVALID" "${path}/reference" (attrs.reference or null);
          classification = requireString "NR_SCHEMA_SHAPE_INVALID" "${path}/classification" (
            attrs.classification or null
          );
          _classification =
            requireEqual "NR_SCHEMA_SHAPE_INVALID" "${path}/classification" "protected"
              classification;
          _material =
            if containsForbiddenProtectedField attrs then
              fail "NR_PROTECTED_VALUE_EXPOSED" path "protected material field is forbidden"
            else
              true;
        in
        builtins.deepSeq [ ref _classification _material ] true;
    in
    builtins.deepSeq (builtins.genList (index: validateOne index (builtins.elemAt refs index)) (
      builtins.length refs
    )) true;

  validateScope =
    scope: networkData:
    let
      scopeKind = scope.kind or null;
      scopeIdentity = scope.identity or null;
      sites = builtins.attrNames networkData;
    in
    if scopeKind == "complete-artifact" then
      true
    else if scopeKind == "site" then
      if builtins.length sites == 0 then
        fail "NR_SCOPE_MISMATCH" "/network/data"
          "network data is empty for site scope \"${scopeIdentity}\""
      else if builtins.length sites != 1 || builtins.elemAt sites 0 != scopeIdentity then
        fail "NR_SCOPE_MISMATCH" "/network/data"
          "site scope \"${scopeIdentity}\" does not match network data sites ${builtins.toJSON sites}"
      else
        true
    else
      fail "NR_SCOPE_MISMATCH" "/requestScope/kind" "unsupported scope kind \"${scopeKind}\"";

  # Upstream coverage accounting, computed from the artifact's own network
  # content plus the declared invariants.
  #
  # A bundle no longer ships one record per CPM leaf. It ships the invariants
  # that decide a path's classification and versioned rule, plus a
  # `coverageIdentity` bound to the canonical artifact identity. Verification
  # recomputes the same accounting from `network.data` and compares. The answer
  # is therefore identical to the expanded form, without carrying 341k rows that
  # no consumer reads.
  coverageInvariantsFor =
    bundle:
    let
      declared = bundle.coverageInvariants or { };
      attrs = requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/coverageInvariants" declared;
      classification = requireString "NR_COVERAGE_INVALID" "/coverageInvariants/classification" (
        attrs.classification or null
      );
      transformationRule = requireString "NR_COVERAGE_INVALID" "/coverageInvariants/transformationRule" (
        attrs.transformationRule or null
      );
      _classification =
        if
          builtins.elem classification [
            "realized"
            "not-applicable"
            "rejected-unsupported"
          ]
        then
          true
        else
          fail "NR_COVERAGE_INVALID" "/coverageInvariants/classification" "unsupported classification";
    in
    builtins.deepSeq [ classification transformationRule _classification ] {
      inherit classification transformationRule;
    };

  # Rebuild the per-path accounting from bundle network content.
  canonicalCoverageRows =
    bundle:
    let
      invariants = coverageInvariantsFor bundle;
      records = paths.leafRecords {
        value = bundle.network.data;
        rootPath = "/control_plane_model";
      };
      stripPrefix =
        prefix: value:
        let
          plen = builtins.stringLength prefix;
        in
        if
          builtins.stringLength value >= plen
          && builtins.substring 0 plen value == prefix
        then
          builtins.substring plen (builtins.stringLength value - plen) value
        else
          fail "NR_UPSTREAM_DESTINATION_INVALID" value "source path is outside control_plane_model";
    in
    map (record: {
      sourcePath = record.path;
      destinationPath = "/network/data" + stripPrefix "/control_plane_model" record.path;
      inherit (invariants) classification transformationRule;
    }) records;

  # FS-167: the identity of the accounting, computed from what DETERMINES it --
  # the artifact's own network content digest plus the declared invariants -- and
  # not from the expanded rows.
  #
  # The rows are a total map over the content's leaves, so hashing them proved
  # nothing that the content digest plus the invariants does not, while it
  # required materialising one row per leaf -- measured 3,315,470 rows on the
  # neon site -- together with a rebuilt destination string for each of them, on
  # every verification of every bundle. FS-167 requires the enumeration not be
  # carried in the artifact; this is the same requirement applied to the check,
  # which otherwise rebuilt the very thing it is not allowed to ship.
  #
  # The identity stays recomputable from the artifact alone and still detects a
  # leaf changed after the identity was recorded (SMS NR-COV-N8): the content
  # digest is taken over `network.data`, which is carried in the bundle.
  #
  # `coverageIdentityFor` exists so the producer, which has just hashed the same
  # content for `sources.cpm.digest`, does not serialise it a second time to
  # derive this. One definition, two entry points.
  coverageIdentityFor = { networkDigest, invariants }: builtins.hashString "sha256" (builtins.toJSON {
    inherit networkDigest invariants;
  });

  computeCoverageIdentity =
    bundle:
    coverageIdentityFor {
      networkDigest = builtins.hashString "sha256" (builtins.toJSON bundle.network.data);
      invariants = coverageInvariantsFor bundle;
    };

  validateCoverage =
    coverage:
    let
      rows = requireList "NR_SCHEMA_SHAPE_INVALID" "/upstreamCoverage" coverage;
      validateOne =
        index: row:
        let
          path = "/upstreamCoverage/${toString index}";
          attrs = requireAttrs "NR_SCHEMA_SHAPE_INVALID" path row;
          sourcePath = requireString "NR_COVERAGE_INVALID" "${path}/sourcePath" (attrs.sourcePath or null);
          destinationPath = requireString "NR_COVERAGE_INVALID" "${path}/destinationPath" (
            attrs.destinationPath or null
          );
          classification = requireString "NR_COVERAGE_INVALID" "${path}/classification" (
            attrs.classification or null
          );
          transformationRule = requireString "NR_COVERAGE_INVALID" "${path}/transformationRule" (
            attrs.transformationRule or null
          );
          _source =
            if startsWithSlash sourcePath then
              true
            else
              fail "NR_COVERAGE_INVALID" "${path}/sourcePath" "expected JSON pointer";
          _destination =
            if startsWithSlash destinationPath then
              true
            else
              fail "NR_COVERAGE_INVALID" "${path}/destinationPath" "expected JSON pointer";
          _classification =
            if
              builtins.elem classification [
                "realized"
                "not-applicable"
                "rejected-unsupported"
              ]
            then
              true
            else
              fail "NR_COVERAGE_INVALID" "${path}/classification" "unsupported classification";
        in
        builtins.deepSeq
          [
            sourcePath
            destinationPath
            transformationRule
            _source
            _destination
            _classification
          ]
          {
            inherit sourcePath destinationPath;
          };
      validated = builtins.genList (index: validateOne index (builtins.elemAt rows index)) (
        builtins.length rows
      );
      sourcePaths = map (row: row.sourcePath) validated;
      destinationPaths = map (row: row.destinationPath) validated;
      _uniqueSources =
        if uniqueStrings sourcePaths then
          true
        else
          fail "NR_COVERAGE_INVALID" "/upstreamCoverage" "duplicate source path";
      _uniqueDestinations =
        if uniqueStrings destinationPaths then
          true
        else
          fail "NR_COVERAGE_INVALID" "/upstreamCoverage" "duplicate destination path";
    in
    builtins.deepSeq [ validated _uniqueSources _uniqueDestinations ] true;

  # The bundle's platform-neutral network content.
  #
  # A renderer's job is to map canonical objects onto platform mechanics. The
  # objects themselves belong to the producer and must reach the renderer
  # through the validated bundle, not through the control-plane artifact that
  # `network.data` wraps. This section is therefore validated on its own terms:
  #
  #   * only collections the schema names may appear (a producer cannot widen
  #     the contract by publishing an extra collection);
  #   * every collection is a list or an attribute set (a scalar would not be a
  #     collection and a renderer could not map it);
  #   * entries are attribute sets (each canonical object has its own fields).
  #
  # Absent is allowed: a bundle realized from a producer that publishes no
  # canonical collections is still a valid bundle. It is not, however, a bundle
  # a peer renderer can map, which is why the renderer-boundary check lives in
  # the renderer that consumes the field.
  #
  # THE CLOSED SET IS A PARAMETER, AND THE DEFAULT IS THIS SCHEMA'S OWN.
  #
  # It used to be read straight from the module-level `schema`, which is the file
  # on disk. That made the set un-injectable, and a fixture that admitted a
  # *pending* collection had no way to say so: the realization layer's
  # FS-310-HDS-040-SDS-010-SMS-101 test patches `schema.schema.bundle` so the
  # projection carries a collection the producer does not publish yet, and its
  # patched set reached the projection but not this validator -- so the test
  # passed only while the pinned schema happened to name the collection, and went
  # red the moment the closed set was reconciled with the producer
  # (`NR_SCHEMA_SHAPE_INVALID: /canonical: unknown canonical collections
  # ["canonicalFirewallRules"]`).
  #
  # A fixture is not an authority, so this does not widen anything: the exported
  # default is still this schema's set, and only a caller that deliberately passes
  # its own list -- a fixture, or a downstream validator built on a projected
  # schema -- can admit more. `validateCanonical` keeps its old signature.
  validateCanonicalWithCollections =
    collections: value:
    let
      canonical = requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/canonical" value;
      names = builtins.attrNames canonical;
      unknown = builtins.filter (name: !(builtins.elem name collections)) names;
      _unknown =
        if unknown == [ ] then
          true
        else
          fail "NR_SCHEMA_SHAPE_INVALID" "/canonical"
            "unknown canonical collections ${builtins.toJSON unknown}";
      # FS-172-HDS-020-SDS-010-SMS-010: collections are read through the one
      # boundary reader, by name, instead of `canonical.${name}`. An unknown
      # name is still refused by `_unknown`; this list only narrows the shape
      # check to the names the closed set admits.
      published = canonicalInput { inherit canonical; };
      # THE READER NAMES THIS SCHEMA SET, SO A CALLER-ADMITTED NAME IS READ HERE.
      # `canonicalInput` is the one production reader and it names exactly the
      # collections the schema admits, by design -- so a collection a caller passed
      # in through `collections` is, by definition, absent from it. Falling back to
      # the value already in hand for that name keeps the shape check honest for
      # the names the caller widened the set with, without adding an accessor for a
      # collection no schema names.
      valueOf = name: if published ? ${name} then published.${name} else canonical.${name} or null;
      known = builtins.filter (name: builtins.elem name collections) names;
      checkCollection =
        name:
        let
          path = "/canonical/${name}";
          # One canonical collection may be a flat list of objects, a keyed
          # attribute set of objects, or a record of such (the producer
          # publishes `canonicalRuntimeTargets = { targets = [...]; }` and
          # `canonicalSites = { sites = [...]; overlays = [...]; }`).
          #
          # What the schema can honestly say about a collection's contents.
          #
          # The producer publishes all of these, measured against the CPM for
          # wireguard-provider-overlay:
          #
          #   canonicalInterfaces      [ { .. } ]                 a list of objects
          #   canonicalRoutes          [ { .. } ]
          #   canonicalSites           { sites = [ { .. } ]; overlays = [ .. ]; }
          #   canonicalRuntimeTargets  { targets = [ { .. } ]; }
          #   canonicalWireGuard       { providers = { <overlay> = { .. }; };
          #                              contracts = { wireguard = { <overlay> = { .. }; }; }; }
          #
          # The last one settles it: `canonicalWireGuard.contracts.wireguard` is
          # an attribute set of objects, nested two deep, so "two levels only"
          # is wrong -- and it rejected a real bundle when this validator said
          # so. Structure alone cannot distinguish "one more collection level"
          # (`contracts.wireguard`) from "an object's own fields" (`{ dst =
          # "10.0.0.0/8"; }`); both are attribute sets, and descending into the
          # second rejects real objects while stopping at the first lets a
          # scalar through.
          #
          # So the schema checks what it can prove without guessing: the
          # collection exists, is named in the closed set, and is a list or an
          # attribute set. Content-level claims belong to the consumer, which
          # knows what it is looking for and fails closed when the field it maps
          # is absent (network-renderer-openconfig's OC_TYPE_IDENTITY_UNMAPPED is
          # the existing example).
          #
          # History, because both wrong versions were shipped and reverted:
          # "an attribute set is a valid entry, stop" ACCEPTED
          # `{ sites = { oops = 1; }; }` -- a scalar one wrapper down; "every
          # leaf must be an attribute set" REJECTED `{ dst = "..."; }`. Neither
          # is a rule the data supports.
          collection = valueOf name;
          _isList = builtins.isList collection;
          _isAttrs = builtins.isAttrs collection;
          _shape =
            if _isList || _isAttrs then
              true
            else
              fail "NR_SCHEMA_SHAPE_INVALID" path
                "expected a list or an attribute set, found a ${builtins.typeOf collection}";
        in
        _shape;
    in
    builtins.deepSeq [ _unknown (builtins.map checkCollection known) ] true;

  validateCanonical = validateCanonicalWithCollections schema.bundle.canonicalCollections;

  # FS-267-HDS-010-SDS-010-SMS-010: every published runtime target states the
  # ROLES IT HOLDS, as a set. A target that is both a core and an overlay
  # terminator has to say so; a scalar can only name one, so whichever function
  # lost the name stopped being addressable downstream and the renderer had to
  # infer it back from a whole-node fact blob.
  #
  # This is the gate that makes the upstream fix land before any renderer can
  # proceed: a bundle whose targets publish no roles is rejected HERE, at the
  # schema, instead of being patched over in a renderer.
  validateRuntimeTargetRoles =
    canonical:
    let
      declaredRoles = schema.runtimeTargetRoles;
      published = canonicalInput { inherit canonical; };
      entries =
        let
          raw = published.canonicalRuntimeTargets;
        in
        if builtins.isAttrs raw && builtins.hasAttr "targets" raw then raw.targets
        else if builtins.isList raw then raw
        else [ ];
      checkOne =
        entry:
        let
          target = entry.target or "<unnamed>";
          roles = entry.roles or null;
          context = "/canonical/canonicalRuntimeTargets/${target}/roles";
        in
        if !(builtins.isAttrs roles) then
          fail "NR_RUNTIME_TARGET_ROLES_MISSING" context
            "runtime target '${target}' publishes no role record; expected { ${declaredRoles.primaryField} = <role>; ${declaredRoles.holdsField} = [ <role> ... ]; } so a co-located target can state every role it holds"
        else
          let
            primary = roles.${declaredRoles.primaryField} or null;
            holds = roles.${declaredRoles.holdsField} or null;
            uniqueHolds = builtins.foldl' (acc: r: if builtins.elem r acc then acc else acc ++ [ r ]) [ ] holds;
            sortedUnique =
              builtins.isList holds
              && holds == builtins.sort builtins.lessThan uniqueHolds;
            allStrings = builtins.isList holds && builtins.all builtins.isString holds;
          in
          if !(builtins.isString primary) then
            fail "NR_RUNTIME_TARGET_ROLES_INVALID" context
              "runtime target '${target}' role record has no string '${declaredRoles.primaryField}'"
          else if !(builtins.isList holds) then
            fail "NR_RUNTIME_TARGET_ROLES_INVALID" context
              "runtime target '${target}' role record has no list '${declaredRoles.holdsField}'"
          else if holds == [ ] then
            fail "NR_RUNTIME_TARGET_ROLES_INVALID" context
              "runtime target '${target}' holds no roles"
          else if !allStrings then
            fail "NR_RUNTIME_TARGET_ROLES_INVALID" context
              "runtime target '${target}' role set contains a non-string"
          else if !sortedUnique then
            fail "NR_RUNTIME_TARGET_ROLES_INVALID" context
              "runtime target '${target}' role set must be sorted and unique (${declaredRoles.invariants})"
          else if !(builtins.elem primary holds) then
            fail "NR_RUNTIME_TARGET_ROLES_INVALID" context
              "runtime target '${target}' primary role '${primary}' is not in its role set ${builtins.toJSON holds}"
          else
            true;
    in
    builtins.deepSeq (builtins.map checkOne entries) true;

  # FS-167/FS-168: verifying an artifact is not the place to recompute hashes
  # the producer already derived from the same content. `expectedIdentity` lets a
  # caller that just built the bundle hand its identity over instead of forcing a
  # second serialisation of `network.data` (118 MB of JSON on the neon site).
  # Omitting it keeps the standalone verification honest: the identity is then
  # recomputed from content.
  validateBundle =
    bundle:
    validateBundleWith { inherit bundle; };

  validateBundleWith =
    # `canonicalCollections` is the same seam as `validateCanonicalWithCollections`:
    # the default is this schema set, and only a caller that deliberately passes a
    # list can admit a collection this schema does not name yet (a fixture proving
    # a pending projection). Without it, patching `schema.schema.bundle` reached
    # the projection but every validator re-applied the on-disk set.
    { bundle
    , expectedIdentity ? computeBundleIdentity bundle
    , canonicalCollections ? schema.bundle.canonicalCollections
    }:
    let
      candidate = requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/" bundle;
      kind = requireString "NR_SCHEMA_SHAPE_INVALID" "/kind" (candidate.kind or null);
      revision = requireString "NR_SCHEMA_UNKNOWN" "/schemaRevision" (candidate.schemaRevision or null);
      identity = requireString "NR_SCHEMA_SHAPE_INVALID" "/bundleIdentity" (
        candidate.bundleIdentity or null
      );
      scope = requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/requestScope" (candidate.requestScope or null);
      scopeIdentity = requireString "NR_SCHEMA_SHAPE_INVALID" "/requestScope/identity" (
        scope.identity or null
      );
      sources = requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/sources" (candidate.sources or null);
      cpmSource = requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/sources/cpm" (sources.cpm or null);
      sourceIdentity = requireString "NR_SCHEMA_SHAPE_INVALID" "/sources/cpm/identity" (
        cpmSource.identity or null
      );
      sourceDigest = requireString "NR_SCHEMA_SHAPE_INVALID" "/sources/cpm/digest" (
        cpmSource.digest or null
      );
      network = requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/network" (candidate.network or null);
      networkData = requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/network/data" (network.data or null);
      # `network.data` is either the enterprise -> site map itself (the schema's
      # own fixture shape) or the control-plane envelope that carries it (the
      # realized bundle shape: `{ data = <enterprise map>; ... }`). Validate the
      # enterprise map all the way down: a producer that adds a non-site value
      # there is inventing network content the canonical bundle must not carry.
      # The envelope's own fields are the control plane's artifact contract, not
      # this schema's, so they are not policed by name here.
      # Producers hand over either the CPM envelope (`{ data = ... }`) or the
      # CPM build result, which wraps that envelope as
      # `{ control_plane_model = <envelope>; endpointInventory; ... }`. The
      # schema validates the enterprise map; the wrapper's other fields are the
      # control plane's artifact contract and are not policed here.
      enterpriseMap =
        if
          builtins.isAttrs (networkData.control_plane_model or null)
          && builtins.isAttrs (networkData.control_plane_model.data or null)
        then
          networkData.control_plane_model.data
        else
          networkData.data or networkData;
      _networkDataShape = builtins.deepSeq (
        builtins.mapAttrs
          (
            enterpriseName: sites:
            builtins.deepSeq
              (
                builtins.mapAttrs
                  (
                    siteName: siteData:
                    requireAttrs "NR_SCHEMA_SHAPE_INVALID"
                      "/network/data/${enterpriseName}/${siteName}"
                      siteData
                  )
                  (requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/network/data/${enterpriseName}" sites)
              )
              true
          )
          (requireAttrs "NR_SCHEMA_SHAPE_INVALID" "/network/data" enterpriseMap)
      ) true;
      # FS-161-HDS-010-SDS-010-SMS-010: reject unknown extensions. A producer
      # that adds a field the schema does not define is adding unvalidated
      # artifact content (including a second platform-binding sidecar).
      allowedFields = schema.bundle.required ++ schema.bundle.optional ++ [ "validation" ];
      unknownFields = builtins.filter (name: !(builtins.elem name allowedFields)) (
        builtins.attrNames candidate
      );
      _unknownFields =
        if unknownFields == [ ] then
          true
        else
          fail "NR_SCHEMA_SHAPE_INVALID" "/"
            "unknown bundle extension fields ${builtins.toJSON unknownFields}";
      provenance = requireAttrs "NR_PROVENANCE_INVALID" "/provenance" (candidate.provenance or null);
      producer = requireString "NR_PROVENANCE_INVALID" "/provenance/producer" (
        provenance.producer or null
      );
      producerRevision = requireString "NR_PROVENANCE_INVALID" "/provenance/producerRevision" (
        provenance.producerRevision or null
      );
      transformationRuleSet = requireString "NR_PROVENANCE_INVALID" "/provenance/transformationRuleSet" (
        provenance.transformationRuleSet or null
      );
      _kind = requireEqual "NR_SCHEMA_SHAPE_INVALID" "/kind" schema.bundle.kind kind;
      _revision = requireEqual "NR_SCHEMA_UNKNOWN" "/schemaRevision" schema.bundle.revision revision;
      _identity = requireEqual "NR_ARTIFACT_DIGEST_MISMATCH" "/bundleIdentity" expectedIdentity identity;
      _scope = validateScope scope networkData;
      _protected = validateProtectedReferences (candidate.protectedReferences or null);
      # Expansion is optional now. When it is present it must agree with the
      # accounting recomputed from network content, so the two forms can never
      # diverge; when it is absent only the recomputed form is checked.
      _expanded =
        if candidate ? upstreamCoverage then
          builtins.deepSeq (validateCoverage candidate.upstreamCoverage) (
            let
              expanded = map (row: {
                sourcePath = row.sourcePath or null;
                destinationPath = row.destinationPath or null;
                classification = row.classification or null;
                transformationRule = row.transformationRule or null;
              }) candidate.upstreamCoverage;
              recomputed = canonicalCoverageRows candidate;
            in
            if builtins.toJSON expanded == builtins.toJSON recomputed then
              true
            else
              fail "NR_COVERAGE_IDENTITY_MISMATCH" "/upstreamCoverage"
                "expanded coverage disagrees with the recomputed accounting"
          )
        else
          true;
      declaredCoverageIdentity = requireString "NR_COVERAGE_INVALID" "/coverageIdentity" (
        candidate.coverageIdentity or null
      );
      _coverageIdentity =
        if declaredCoverageIdentity == computeCoverageIdentity candidate then
          true
        else
          fail "NR_COVERAGE_IDENTITY_MISMATCH" "/coverageIdentity"
            "recomputed accounting disagrees with the delivered coverage identity";
      _canonical =
        if candidate ? canonical then
          validateCanonicalWithCollections canonicalCollections candidate.canonical
        else
          true;
    in
    builtins.deepSeq
      [
        _kind
        _revision
        _unknownFields
        _identity
        _networkDataShape
        _scope
        scopeIdentity
        sourceIdentity
        sourceDigest
        networkData
        producer
        producerRevision
        transformationRuleSet
        _protected
        _expanded
        _coverageIdentity
        _canonical
      ]
      {
        valid = true;
        artifactKind = schema.bundle.kind;
        schemaRevision = schema.bundle.revision;
        artifactIdentity = identity;
        inherit schemaSetIdentity scopeIdentity;
      };

  validatePlatformBinding =
    binding:
    let
      candidate = requireAttrs "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/" binding;
      unknownTopLevel = builtins.filter (
        name: !(builtins.elem name schema.platformBinding.allowedTopLevel)
      ) (builtins.attrNames candidate);
      kind = requireString "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/kind" (candidate.kind or null);
      revision = requireString "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/schemaRevision" (
        candidate.schemaRevision or null
      );
      identity = requireString "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/bindingIdentity" (
        candidate.bindingIdentity or null
      );
      bundleIdentity = requireString "NR_PLATFORM_BINDING_IDENTITY_MISMATCH" "/bundleIdentity" (
        candidate.bundleIdentity or null
      );
      target = requireString "NR_PLATFORM_BINDING_TARGET_MISMATCH" "/target" (candidate.target or null);
      scope = requireAttrs "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/requestScope" (
        candidate.requestScope or null
      );
      scopeIdentity = requireString "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/requestScope/identity" (
        scope.identity or null
      );
      categories = requireAttrs "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/categories" (
        candidate.categories or null
      );
      categoryNames = builtins.attrNames categories;
      unknownCategories = builtins.filter (
        name: !(builtins.elem name schema.platformBinding.allowedCategories)
      ) categoryNames;
      provenance = requireAttrs "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/provenance" (
        candidate.provenance or null
      );
      producer = requireString "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/provenance/producer" (
        provenance.producer or null
      );
      producerRevision =
        requireString "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/provenance/producerRevision"
          (provenance.producerRevision or null);
      _kind = requireEqual "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/kind" schema.platformBinding.kind kind;
      _revision =
        requireEqual "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/schemaRevision" schema.platformBinding.revision
          revision;
      # A category name must be one the schema lists, AND its content must be a
      # shape the schema names.
      #
      # Checking only the name let a binding bundle carry an arbitrary bag under
      # `deployment` and still validate, so a renderer that needs a deployment
      # fact had no way to tell a modelled one from an invented one -- and no
      # canonical place to read it from, which is why
      # network-renderer-access-endpoint-nixos read the plain CPM and failed
      # RR_RAW_CPM_INPUT. The shape is what makes the category usable.
      categoryShapes = schema.platformBinding.categories or { };
      unknownCategoryFields =
        builtins.concatMap (
          name:
          let
            shape = categoryShapes.${name} or null;
            body = categories.${name} or null;
          in
          if
            shape == null
            || !(builtins.isAttrs body)
            || !(builtins.isList (shape.allowed or null))
          then
            [ ]
          else
            map (field: "${name}.${field}") (
              builtins.filter (
                field:
                let
                  # Category entries are dotted keys: `deployment.hosts.router`
                  # names the `hosts` fact. Compare on the segment after the
                  # category name, which is the fact the shape governs.
                  # `"\\."`, not `"\."`: a lone backslash is not a Nix escape, so
                  # `"\."` collapses to a bare `.`, which is a zero-width regex
                  # match. `builtins.split` then splits between EVERY character
                  # and yields only empty strings, so `fact` never equalled a real
                  # name and every dotted key under a shaped category was reported
                  # unknown. That made this check unusable to enable -- which is
                  # how it stayed computed-but-unforced.
                  parts = builtins.filter builtins.isString (
                    builtins.split "\\." field
                  );
                  rest = if parts == [ ] then [ ] else builtins.tail parts;
                  fact = if rest == [ ] then field else builtins.head rest;
                in
                !(builtins.elem fact shape.allowed)
              ) (builtins.attrNames body)
            )
        ) categoryNames;
      _categories =
        if unknownCategories == [ ] then
          true
        else
          fail "NR_PLATFORM_BINDING_CATEGORY_UNKNOWN" "/categories" (builtins.toJSON unknownCategories);
      _categoryShape =
        if unknownCategoryFields == [ ] then
          true
        else
          fail "NR_SCHEMA_SHAPE_INVALID" "/categories"
            "unknown category fields ${builtins.toJSON unknownCategoryFields}";
      _authority =
        if containsBindingAuthority categories then
          fail "NR_PLATFORM_BINDING_AUTHORITY" "/categories" "network authority field is forbidden"
        else
          true;
      _sidecars =
        if unknownTopLevel == [ ] then
          true
        else
          fail "NR_PLATFORM_SIDECAR_STACKED" "/"
            "one normalized platform-binding bundle is allowed; unexpected top-level fields ${builtins.toJSON unknownTopLevel}";
      _protected =
        if containsForbiddenProtectedField (categories.secretDelivery or { }) then
          fail "NR_PROTECTED_VALUE_EXPOSED" "/categories/secretDelivery"
            "protected material field is forbidden"
        else
          true;
      expectedIdentity = computeBindingIdentity candidate;
      _identity =
        requireEqual "NR_PLATFORM_BINDING_IDENTITY_MISMATCH" "/bindingIdentity" expectedIdentity
          identity;
    in
    builtins.deepSeq
      [
        _kind
        _revision
        _categories
        _categoryShape
        _sidecars
        _authority
        _protected
        _identity
        bundleIdentity
        target
        scopeIdentity
        producer
        producerRevision
      ]
      {
        valid = true;
        artifactKind = schema.platformBinding.kind;
        schemaRevision = schema.platformBinding.revision;
        artifactIdentity = identity;
        inherit
          bundleIdentity
          target
          schemaSetIdentity
          scopeIdentity
          ;
        categoryNames = categoryNames;
      };

  validatePlatformBindingCanonical =
    binding: canonicalBundle:
    let
      _envelope = validatePlatformBinding binding;
      candidate = requireAttrs "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/" binding;
      categories = requireAttrs "NR_PLATFORM_BINDING_SCHEMA_INVALID" "/categories" (
        candidate.categories or null
      );
      bundleForResolution = canonicalBundle;
      expectedTarget = canonicalBundle.target or canonicalBundle.expectedTarget or null;

      # NR-BIND-N4: target must match
      _target =
        if expectedTarget != null then
          requireEqual "NR_PLATFORM_BINDING_TARGET_MISMATCH" "/target" expectedTarget
            (candidate.target or null)
        else
          true;

      # NR-BIND-N6: bundle identity must match canonical
      canonicalIdentity =
        if canonicalBundle ? bundleIdentity then
          canonicalBundle.bundleIdentity
        else if canonicalBundle ? artifactIdentity then
          canonicalBundle.artifactIdentity
        else
          null;
      _bundleIdentity =
        if canonicalIdentity != null then
          requireEqual "NR_PLATFORM_BINDING_IDENTITY_MISMATCH" "/bundleIdentity" canonicalIdentity
            (candidate.bundleIdentity or null)
        else
          true;

      # NR-BIND-N5: every canonicalPath reference must exist in the bundle data
      collectCanonicalPaths =
        value:
        if builtins.isAttrs value then
          builtins.concatMap (
            name:
            if name == "canonicalPath" && builtins.isString value.${name} then
              [ value.${name} ]
            else
              collectCanonicalPaths value.${name}
          ) (builtins.attrNames value)
        else if builtins.isList value then
          builtins.concatMap collectCanonicalPaths value
        else
          [ ];

      # Resolve a JSON pointer path against attrs
      resolvePointer =
        path: attrs:
        let
          splitPath =
            s:
            let
              slash = builtins.match "([^/]*)/(.*)" s;
            in
            if s == "" then [ ] else if slash == null then [ s ] else [ (builtins.elemAt slash 0) ] ++ splitPath (
              builtins.elemAt slash 1
            );
          stripLeadingSlash =
            s:
            if builtins.substring 0 1 s == "/" then builtins.substring 1 (builtins.stringLength s - 1) s else s;
          segments = splitPath (stripLeadingSlash path);
          resolve =
            segs: current:
            if segs == [ ] then
              true
            else if !builtins.isAttrs current then
              false
            else
              resolve (builtins.tail segs) (current.${builtins.head segs} or null);
        in
        resolve segments attrs;

      canonicalRefs = collectCanonicalPaths categories;
      _refs = builtins.deepSeq (
        builtins.map (
          ref:
          if resolvePointer ref bundleForResolution then
            true
          else
            fail "NR_PLATFORM_BINDING_REFERENCE_MISSING" ref
              "canonical path not found in bundle"
        ) canonicalRefs
      ) true;
    in
    builtins.deepSeq
      [
        _envelope
        _target
        _bundleIdentity
        _refs
        (candidate.target or null)
        (candidate.bundleIdentity or null)
      ]
      (_envelope
        // {
          canonicalBundleIdentity = canonicalIdentity;
          expectedTarget = expectedTarget;
          validatedRefs = canonicalRefs;
        });

  assertBundle = bundle: builtins.deepSeq (validateBundle bundle) bundle;

  assertPlatformBinding = binding: builtins.deepSeq (validatePlatformBinding binding) binding;
in
{
  inherit
    assertBundle
    assertPlatformBinding
    bindingIdentityPayload
    bundleIdentityPayload
    canonicalCoverageRows
    validateBundleWith
    computeBindingIdentity
    computeBundleIdentity
    computeCoverageIdentity
    coverageIdentityFor
    coverageInvariantsFor
    forceAll
    paths
    schema
    schemaMetadata
    schemaSetIdentity
    validateBundle
    validateCanonical
    validateCanonicalWithCollections
    validateRuntimeTargetRoles
    validatePlatformBinding
    validatePlatformBindingCanonical
    validateScope
    # No-duplicate-records, one implementation for every layer.
    duplicateRows
    assertNoDuplicates
    # FS-320-HDS-050-SDS-010-SMS-010: the attachment surface record, exported so producers
    # and renderers share one implementation instead of each carrying its own class list.
    attachmentSurfaceContract
    validateAttachmentSurface
    ;
}
