# Evaluation: isolating untrusted media decoding with HotCell (#791)

> **Status: evaluation, not implemented.** Recommendation in [§5](#5-recommendation).
> Sources: [basecamp/hotcell](https://github.com/basecamp/hotcell) README and
> releases (v1.2.0, 2026-10-13, MIT), and the call sites in this repo.

## 1. Threat

Every capture upload is attacker-controlled bytes. We decode them with libvips
(plus libheif, libde265 and dav1d for HEIC/AVIF) **inside the app container**.
That process also holds the database credentials, the R2 keys, the AI provider
keys and the session secret, and it can reach every service the app uses.
libvips and its format delegates are large C codebases with a long record of
memory-safety bugs. A crafted HEIC, AVIF or TIFF that gains code execution
there gets those secrets. This is the "untrusted upload" boundary in
[`security-model.md`](security-model.md).

Where untrusted bytes are decoded in-process today:

| Site | Input | Risk |
|---|---|---|
| `Captures::IngestJob` → `ImageNormalizer` (sniff, decode, rotate, downscale, JPEG re-encode, LQIP) | **raw upload**, any supported format | **high**: the first decode of attacker bytes |
| Active Storage `ImageAnalyzer::Vips` on blobs that are analyzed | raw blob, if it is analyzed before ingest | medium: header parse only (verify which blobs are analyzed) |
| `RecognitionProviders::Base` downscale | the normalized master (our JPEG) | low |
| `InsuranceDossierRuns::ThumbnailCache` | the normalized master | low |
| `images:*` / `seed_images` rake tasks | operator-run backfills and seeds | low |

Display variants already render at the Cloudflare edge (#572), outside the app.

**The key fact:** after `ImageNormalizer`, everything downstream works on a
JPEG that libvips itself re-encoded, a much narrower attack surface than the
raw upload. Isolating the **first decode** covers most of the risk.

## 2. What HotCell offers

- An unprivileged **sibling container** with no network, no credentials and
  nothing worth stealing on its filesystem. Inputs and outputs travel as file
  descriptors over a UNIX socket on a shared volume. Each call runs in a
  forked worker under configurable memory, wall-clock and disk limits.
- An ordinary Ruby call on the app side (`hotcell-client`). Custom operations
  are written against a `#perform` API, like Active Job.
- **Permanent and transient error classes** registered per cell, so the
  ingest job can tell "reject this file" from "retry later".
- **No silent fallback:** an unconfigured cell raises
  `HotCell::CellNotConfigured`.
- `HotCell.describe_cells` warns at boot about an unreachable or mismatched
  cell. `yabeda-hotcell` adds metrics.
- Drop-in Active Storage analyzers, transformers and previewers. **These need
  Rails 8.2, which is unreleased**; Move is on 8.1.
- Reported overhead: about **8 ms per call** and one extra container per host.
  Basecamp runs it in production.

## 3. Cost and complexity for Move

| Area | Work |
|---|---|
| App | `hotcell-client`, an initializer, and three custom operations (`NormalizeImage`, `DownscaleForRecognition`, `DossierThumbnail`) behind the existing service APIs. `ImageNormalizer::UnsupportedFormat` and `ImageTooLarge` keep their meaning through the permanent-error mapping. |
| Cell | A `hotcell/` directory (Gemfile, Dockerfile, operations) built as a second image, with libvips and the HEIF/AVIF delegates. |
| Deploy | A `hotcell` **Kamal accessory** on the production and `nuc` destinations, sharing a socket volume and gid with the app. Accessories aren't rebooted on deploy, so it must be **booted before** the code that needs it merges (the same cutover rule as the Postgres accessory). |
| Workers | Solid Queue runs the ingest, recognition and dossier jobs, so it must reach the socket too. In the single-image setup, the app and the workers share the mount. |
| Dev and CI | `bin/cli` needs a cell service. CI needs one too, or a client stub in specs plus one integration job against a real cell. |
| Types and boundaries | RBS shims for the `HotCell` client surface. The operations live in the captures pack's public API. |
| Ops | Watch cell memory against 12 MP+ HEIC inputs, and the per-call latency. |

Estimate: one medium PR for the client, operations and specs; one infrastructure
PR for the accessory, `bin/cli` and CI; and a manual accessory cutover. There's
no schema change.

**Main risk:** the "no fallback" rule. Today `ImageNormalizer` passes native
formats through when libvips is missing. With HotCell the right choice is to
**fail closed** (capture fails as retryable) when the cell is down, which makes
the cell a hard dependency for captures.

## 4. Options

| Option | Isolation | Cost | Notes |
|---|---|---|---|
| A. Do nothing | none | none | The accepted risk stays in `security-model.md` |
| B. Phase 1 now: custom operation for `ImageNormalizer` only | **covers the first decode** (§1 high row) | medium | Works on Rails 8.1. libvips stays in the app image for the low-risk sites |
| C. B plus the recognition and dossier operations | the remaining in-app decodes of our own JPEGs | medium+ | Small extra gain, three operations to maintain |
| D. Wait for Rails 8.2, then do everything | full; libvips **removed** from the app image | medium, later | The only way to drop libvips from the app (the AS analyzers need 8.2) |

## 5. Recommendation

**Narrow #791 to option B as a concrete follow-up, and plan D for when Rails
8.2 ships.**

- B moves the one high-risk decode (raw upload → normalized JPEG) into the
  cell. That gives most of the security value at about a third of the full
  cost, and it works on Rails 8.1. The cell fails closed: if it's
  unavailable, the capture fails as retryable, never as an in-process decode.
- Before B, confirm whether Active Storage analyzes the **raw** upload blob
  in-process. If it does, mark raw capture blobs as analyzed (or skip
  analysis) so libvips never parses a raw upload in the app.
- Skip C: those sites only see our own re-encoded JPEG.
- D becomes a separate issue gated on the Rails 8.2 release. It switches to
  the AS client gems and removes libvips from the app `Dockerfile`, which also
  ends the libvips-at-boot friction in dev and CI.

## 6. Follow-up checklist (for the B issue)

- [ ] Confirm which blobs the AS image analyzer parses in-process, and stop it
      for raw capture blobs.
- [ ] `hotcell-client`, initializer, `NormalizeImage` operation, error mapping
      (permanent → `UnsupportedFormat` / `ImageTooLarge`; transient → retryable
      ingest failure).
- [ ] `hotcell` Kamal accessory (production + `nuc`), with no network and no
      secrets in its env. Boot it before merging.
- [ ] `bin/cli` cell service. CI: a client stub plus one real-cell integration
      spec.
- [ ] A crafted or oversized upload that crashes or times out the cell becomes
      a handled capture failure.
- [ ] Docs: `security-model.md` boundary, `architecture.md` diagram,
      `new-app-recipe.md` accessory steps and gotchas.
