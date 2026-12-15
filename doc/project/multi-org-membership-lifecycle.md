# Multi-org membership lifecycle: leave, transfer, remove, delete (#366)

> **Status: design proposal, awaiting product sign-off.** Nothing here is
> implemented yet. The open questions in [§8](#8-open-questions-for-sign-off)
> need an answer before work starts.

## 1. Problem

Since invitations (#608), `MoveInvitations::Accept` adds the invitee to the
inviter's existing organization. Nothing ever removes an
`OrganizationMembership`, so once an org has two members it stays shared for
good. `Accounts::Delete` refuses any user who belongs to a shared org
(`Failure(:owns_shared_data)`). That blocks both sides:

| User | Memberships | Delete account today |
|---|---|---|
| Invitee who signed up through the invite link | inviter's org only | blocked |
| Invitee with an existing account | own solo org + inviter's org | blocked |
| Owner who invited anyone who accepted | own org, now shared | blocked |
| User who never shared | own solo org | works |

The refusal tells the user to "leave or transfer", but no leave or transfer UI
exists, so it's a dead end. No data is lost on this path. It only produces
support tickets.

## 2. Current model (what the design builds on)

```mermaid
erDiagram
  USER ||--o{ ORGANIZATION_MEMBERSHIP : "public schema"
  ORGANIZATION ||--o{ ORGANIZATION_MEMBERSHIP : "role: owner | admin | member"
  ORGANIZATION ||--|| TENANT_SCHEMA : "Apartment, slug = schema"
  TENANT_SCHEMA ||--o{ MOVE : "created_by_id NOT NULL, no FK"
  MOVE ||--o{ MOVE_MEMBERSHIP : "user_id, no FK (admin | contributor | viewer)"
  MOVE ||--o{ MOVE_INTEGRATION_TOKEN : "created_by_user_id NOT NULL"
  MOVE ||--o{ MOVE_INVITATION : "invited_by_id nullable"
  MOVE ||--o{ FIND_LIST_ENTRY : "user_id per user"
  MOVE ||--o{ ACTIVITY : "actor_id nullable"
```

- **Org access** is `Organization.member?(user_id:, slug:)`, enforced at the
  tenant boundary (`TenantController#require_membership!`). Move access is the
  tenant-side `MoveMembership`.
- The tenant tables reference `public.users` across schemas **without foreign
  keys**, so removing a user from an org never cascades into the tenant. Every
  user-keyed tenant row has to be handled explicitly (the table above).
- **The org row lock already exists (#843).** `Accounts::Delete` and
  `MoveInvitations::Accept` both take `SELECT … FOR UPDATE` on the
  `organizations` row. Because Apartment runs as a single server, tenant writes
  inside `Apartment::Tenant.switch` run on the **same connection** and commit
  atomically with the public-schema writes.
- **But today Accept holds that lock only around the org-join.**
  `join_organization` commits and releases the lock before
  `join_move_and_record` writes the tenant `MoveMembership` and activity rows.
  A detach that ran in that gap would remove the org membership, and Accept
  would then add a Move membership for a user who is no longer in the org.
  **Prerequisite (slice 1):** Accept runs both joins in **one** transaction
  under the org lock, so a detach sees either both rows or neither.

## 3. Principles

1. **One lock, one transaction per org.** Each operation below runs under the
   #843 org row lock. It changes the public membership and the tenant rows in
   one transaction, so it can't race an invite acceptance (once Accept holds
   the lock across both of its joins, see §2) or an account deletion. When one operation touches several orgs, it locks them in **org id
   order** so two such operations can't deadlock.
2. **Every org keeps exactly one owner.** Leaving or deleting never orphans an
   org. The owner either transfers first or deletes the whole org (only when it
   is solo).
3. **No content is lost when a person leaves.** Moves, boxes, items and photos
   belong to the org. The leaver's authorship moves to the owner; their access
   rows go.
4. **The same cleanup on every path.** Leave, remove and delete-account-as-member
   all call one shared step (`Organizations::DetachMember`), so the list of
   user-keyed tenant rows lives in one place.

## 4. Flows

### 4.1 Detach a member (shared step)

Under the org lock, in one transaction:

| Row | Action | Why |
|---|---|---|
| `organization_memberships` (public) | delete | loses org access at the tenant boundary |
| `move_memberships` (tenant) | delete the user's rows | loses Move access |
| `moves.created_by_id` | reassign to the org owner | the column is NOT NULL, so the Move needs a creator |
| `move_integration_tokens` created by the user | revoke (`revoked_at`) | a leaver's MCP token must stop authenticating |
| `move_invitations` the user sent, still pending | revoke | a leaver shouldn't keep inviting people in. See open question Q3 |
| `find_list_entries` | delete | personal list, meaningless to others |
| `activities.actor_id` | keep | history stays accurate ("Sam added …") |
| `session_handoff_tokens` (public) aimed at this org | delete | so a handoff can't land them back on the org |

Then emit `organization.member_detached` after commit, with `reason:` set to
`left`, `removed` or `account_deleted` (activity feed and audit). A member who
is still the **only `admin` of a Move** passes that Move's admin role to the
org owner (added to the Move as `admin` if needed), so no Move is left without
an admin.

### 4.2 Leave an org (member or admin)

`/organization/leave` (org subdomain), confirm dialog, then `Organizations::Leave`:

- The owner can't leave (`Failure(:owner_must_transfer)`); the UI shows
  "Transfer ownership first".
- Afterwards the user is sent to their **primary remaining org**
  (`Organization.primary_for`) on its own host, with an allow-listed toast key
  (the #844/#861 mechanism). If they have no org left, they go to the apex.
  See §6 and Q4.

### 4.3 Transfer ownership (owner)

`Organizations::TransferOwnership(owner:, to:)`, under the org lock:

- `to` must already be a member of the org (`Failure(:not_a_member)`).
- In one transaction: the new owner becomes `owner` and the old owner becomes
  `admin`. The single-owner invariant holds at commit.
- The old owner can then leave like any admin.
- No email confirmation from the recipient in v1. See Q2.

### 4.4 Remove a member (owner or admin)

`Organizations::RemoveMember(by:, user:)` = §4.1 with `reason: removed`. An
admin can remove members but not the owner or another admin. This is what lets
an owner turn a shared org back into a solo org without transferring it.

### 4.5 Delete account

```mermaid
flowchart TD
  A[Delete account] --> B{For each org, in id order, under its lock}
  B -->|sole member| C[Tear down: drop schema, purge blobs, delete org row - as today]
  B -->|shared, user is NOT owner| D[Detach member, reason account_deleted]
  B -->|shared, user IS owner| E[Refuse: owner_must_transfer, before anything is touched]
  C --> F[Delete user row]
  D --> F
  E --> G[Alert with a link to Transfer ownership on that org]
```

- **Pre-check first, then act.** The owner refusal is checked for **all** orgs
  in a read-only pass, so a user who owns a shared org gets a clear refusal
  with nothing half-done. Under each lock the action rechecks (the #843
  pattern). If something changed since the pre-check (for example, someone
  joined a solo org), it stops with `:organization_became_shared`, as today.
- `:owns_shared_data` is replaced by `:owner_must_transfer`, carrying the org
  name. The copy changes from "an organization you don't own" (wrong for
  owners) to "You own *Acme*, which other people use. Transfer it to another
  member, or remove them, before deleting your account."
- The Danger zone shows this **before** the confirm dialog (UX rule 1: no dead
  end after the confirmation).

## 5. Sequence: member deletes their account

```mermaid
sequenceDiagram
  participant U as Member (on acme subdomain)
  participant AC as AccountsController
  participant AD as Accounts::Delete
  participant DB as Postgres (one connection)
  U->>AC: DELETE /account
  AC->>AD: call(user)
  AD->>DB: pre-check: owns a shared org? (no)
  loop each org, id order
    AD->>DB: BEGIN; SELECT organizations FOR UPDATE
    AD->>DB: recheck role + member count
    AD->>DB: detach member (public + SET search_path acme)
    AD->>DB: COMMIT
  end
  AD->>DB: delete user (auth rows cascade)
  AD-->>AC: Success
  AC-->>U: 303 to apex ?notice=account_deleted (host-only session is gone)
```

## 6. Auth and tenancy implications

- **Host-only sessions (#280).** Leaving or being removed doesn't end the
  session on that subdomain, but the next request fails
  `member_of_current_tenant?` and gets the non-disclosing 404. The leaver's own
  request redirects them away (§4.2), so they never see the 404. A *removed*
  member who has a tab open sees the 404 on their next click; that's
  acceptable, and a later improvement could redirect them to the apex instead.
- **Cross-host messages.** Any toast shown after a redirect to another host
  uses the allow-listed query key mechanism (`WelcomeController`), never the
  flash. A flash would be lost across hosts.
- **Live updates.** Turbo Stream subscriptions are signed by stream name and
  don't recheck membership, so an open WebSocket keeps receiving that Move's
  broadcasts until the page reloads. The exposure is the same as today when a
  Move membership is removed, and it's limited to updates broadcast while the
  page stays open. Accept it for v1, and note it in `security-model.md` when
  this ships.
- **MCP tokens.** These authenticate per Move and don't check org membership,
  which is why detach revokes the tokens the leaver created (§4.1). Tokens
  other members created stay valid.
- **No org left.** An invitee who signed up through the link and leaves their
  only org has no org. Today `ensure_personal_organization` runs only at
  verification. Either create a personal org on the next login when none
  exists, or land them on an apex "You're not in any organization" page.
  See Q4.
- **Onboarding and handoff.** `Organization.primary_for` and
  `SessionHandoffs::TargetResolver` already read live memberships, so they
  follow the change. Handoff tokens aimed at the old org are deleted (§4.1).
- **Packwerk.** The new actions live in `packs/organizations` and call the
  public APIs of `move_memberships`, `move_integration_tokens`,
  `move_invitations` and `session_handoffs` (`FindListEntry` is a root
  model). Check
  each pack's `dependencies` and `visible_to`. `packs/accounts` depends on
  `organizations` for `DetachMember`.

## 7. Delivery slices (after sign-off)

1. Widen the lock in `MoveInvitations::Accept` to cover both joins (§2), then
   `Organizations::DetachMember` and `Organizations::Leave` (members and
   admins), with UI. Accounts::Delete then detaches non-owners. **This alone
   unblocks every invitee.**
2. `Organizations::TransferOwnership` and UI. This unblocks owners.
3. `Organizations::RemoveMember` and the members-list action.
4. Danger zone pre-check copy, and replace `:owns_shared_data` with
   `:owner_must_transfer`.

Each slice ships with a concurrency spec using the #843 NOWAIT two-connection
recipe, plus live checks of the auth journey.

## 8. Open questions for sign-off

| # | Question | Proposed default |
|---|---|---|
| Q1 | Who receives a leaver's `created_by`: the org owner, or each Move's oldest admin? | org owner |
| Q2 | Does ownership transfer need the recipient to accept? | no for v1: same-org members, reversible |
| Q3 | Do a leaver's pending invitations stay valid? | revoke them |
| Q4 | A user who leaves their last org: auto-create a personal org, or show an empty apex page? | auto-create on next sign-in (matches signup) |
| Q5 | Can an owner delete a **shared** org outright (removing everyone)? | no for v1: remove members or transfer first |
| Q6 | Can there be more than one `owner`? | no: keep a single owner and use `admin` for co-management |

Related: #608 (invitations), #843 (org row lock), #844 and #861 (cross-host
messages), [`architecture.md`](architecture.md), [`security-model.md`](security-model.md).
