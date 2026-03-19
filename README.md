# BidRing

BidRing is a Clarity smart contract deployed on the Stacks blockchain that governs end-to-end procurement workflows on-chain. It handles supplier registration and vetting, competitive bid submission, structured multi-evaluator scoring, and a quorum-based ratification process for contract awards. Every stage of the procurement lifecycle — from drafting a tender to ratifying a winner — is enforced by contract logic, creating a transparent and tamper-resistant audit trail.

---

## Table of Contents

- [Features](#features)
- [Architecture Overview](#architecture-overview)
  - [Roles](#roles)
  - [Procurement Lifecycle](#procurement-lifecycle)
  - [Supplier Lifecycle](#supplier-lifecycle)
  - [Scoring Model](#scoring-model)
  - [Governance Parameters](#governance-parameters)
- [Error Codes](#error-codes)
- [Contract Functions](#contract-functions)
  - [Admin Management](#admin-management)
  - [Evaluator Management](#evaluator-management)
  - [Ratifier Management](#ratifier-management)
  - [Supplier Registration](#supplier-registration)
  - [Procurement Management](#procurement-management)
  - [Bid Submission](#bid-submission)
  - [Bid Evaluation](#bid-evaluation)
  - [Award Selection](#award-selection)
  - [Ratification](#ratification)
  - [Read-Only Functions](#read-only-functions)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Features

- **Supplier registry with lifecycle management** — Any principal can self-register as a supplier. Admins independently approve, reject, or suspend registrations before a supplier is eligible to bid.
- **Structured procurement drafting** — Admins create procurements with configurable titles, budgets, categories, bid deadlines, and evaluation deadlines, all expressed as Stacks block heights.
- **Deadline-enforced bid window** — Only approved suppliers can submit bids, and only while the procurement is open and the bid deadline has not yet passed. One bid per supplier per procurement is enforced.
- **Multi-evaluator scoring** — Authorized evaluators independently score each bid across three dimensions: technical, financial, and compliance. Scores are accumulated and averaged automatically.
- **Weighted composite scoring** — A weighted composite score (technical 40%, financial 40%, compliance 20%) is computed on-chain, providing a deterministic ranking signal.
- **Quorum-gated award ratification** — An admin proposes a winner; authorized ratifiers then vote approve or reject. Finalization requires a configurable minimum number of approvals and an approve majority.
- **Award nullification and re-selection** — If ratification fails or is disputed, an admin can reject the proposed award, clearing the winner flag and returning the procurement to the evaluation phase for re-selection.
- **Ordered bidder index** — Bidder submission order is preserved in an indexed map, enabling off-chain enumeration of all participants in a procurement.
- **Role separation** — Admins, evaluators, and ratifiers are maintained in independent registries with distinct permissions, preventing any single role from controlling the full award pipeline.

---

## Architecture Overview

### Roles

| Role | Description | Who Assigns |
|---|---|---|
| Contract Owner | Deployer address; bootstrapped as the first admin at initialization. Can remove other admins but cannot be removed. | Deployment |
| Admin | Creates and manages procurements, approves suppliers, proposes winners, and finalizes ratification. | Contract owner or any existing admin |
| Evaluator | Scores bids during the EVALUATING phase. Each evaluator may score a given bid exactly once. | Admin |
| Ratifier | Casts approve or reject votes on a proposed award. Each ratifier may vote once per procurement. | Admin |
| Supplier | Self-registers, submits bids when approved, and updates their own metadata. | Self (any principal) |

### Procurement Lifecycle

```
DRAFT --> OPEN --> EVALUATING --> AWARDED
                       |
                  CANCELLED (from DRAFT, OPEN, or EVALUATING)
```

| Status | Code | Description |
|---|---|---|
| DRAFT | 0 | Procurement created; not yet visible for bidding. |
| OPEN | 1 | Procurement is accepting bids until the bid deadline block. |
| EVALUATING | 2 | Bid window has closed; evaluators are scoring bids. |
| AWARDED | 3 | A winner has been proposed and ratified. |
| CANCELLED | 4 | Procurement has been terminated without an award. |

Transition rules:

- `DRAFT -> OPEN`: Admin calls `open-procurement`; bid deadline must not have passed.
- `OPEN -> EVALUATING`: Admin calls `start-evaluation` after the bid deadline has passed and at least one bid exists.
- `EVALUATING -> AWARDED`: Admin calls `finalize-ratification` after quorum approvals are met.
- `DRAFT | OPEN | EVALUATING -> CANCELLED`: Admin calls `cancel-procurement`.

### Supplier Lifecycle

```
PENDING --> APPROVED --> SUSPENDED
        |
        --> REJECTED
```

| Status | Code | Description |
|---|---|---|
| PENDING | 0 | Newly registered; awaiting admin review. |
| APPROVED | 1 | Cleared to submit bids. |
| REJECTED | 2 | Denied by admin from a non-approved state. |
| SUSPENDED | 3 | Previously approved; now barred from submitting new bids. |

### Scoring Model

Each evaluator submits three scores per bid, each in the range 0–100:

- **Technical score** — Quality, capability, and approach.
- **Financial score** — Price competitiveness and value.
- **Compliance score** — Adherence to requirements and regulations.

The contract accumulates raw score totals across all evaluators. The weighted composite score for a bid is computed as:

```
composite = (total_technical * 40 + total_financial * 40 + total_compliance * 20) / evaluator_count
```

This yields a score scaled to a maximum of 10,000 (100 per criterion * 100 weight unit). The `get-average-composite-score` read-only function returns this value; consumers should divide by 100 to normalize to a 0–100 range if desired.

### Governance Parameters

| Constant | Value | Description |
|---|---|---|
| `RATIFICATION-QUORUM` | 3 | Minimum number of approve votes required to finalize an award. |
| `MAX-SCORE` | 100 | Maximum value for any individual evaluation criterion. |

---

## Error Codes

| Constant | Code | Meaning |
|---|---|---|
| `ERR-NOT-AUTHORIZED` | u100 | Caller does not have the required role. |
| `ERR-NOT-FOUND` | u101 | Referenced record does not exist. |
| `ERR-ALREADY-EXISTS` | u102 | Record already exists (e.g., duplicate bid or supplier). |
| `ERR-INVALID-STATUS` | u103 | Procurement or supplier is not in the expected status for this operation. |
| `ERR-INVALID-PARAMS` | u104 | One or more input parameters failed validation. |
| `ERR-DEADLINE-PASSED` | u105 | The relevant deadline block height has already been reached. |
| `ERR-DEADLINE-NOT-PASSED` | u106 | The relevant deadline has not yet been reached. |
| `ERR-ALREADY-VOTED` | u107 | The caller has already submitted an evaluation or ratification vote. |
| `ERR-QUORUM-NOT-MET` | u108 | Insufficient approve votes to finalize ratification. |
| `ERR-BID-CLOSED` | u109 | Procurement is not in OPEN status for bid acceptance. |
| `ERR-SUPPLIER-NOT-APPROVED` | u110 | Supplier has not been approved and cannot submit bids. |
| `ERR-NO-BIDS` | u111 | Evaluation cannot start because no bids have been submitted. |
| `ERR-ALREADY-RATIFIED` | u113 | Award has already been ratified; no further votes or changes allowed. |

---

## Contract Functions

### Admin Management

#### `add-admin`

```clarity
(define-public (add-admin (new-admin principal)) ...)
```

Grants admin privileges to `new-admin`. Can be called by the contract owner or any existing admin.

| Parameter | Type | Description |
|---|---|---|
| `new-admin` | `principal` | Address to promote to admin. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`.

---

#### `remove-admin`

```clarity
(define-public (remove-admin (target principal)) ...)
```

Revokes admin privileges from `target`. Only the contract owner may call this function. The contract owner cannot remove themselves.

| Parameter | Type | Description |
|---|---|---|
| `target` | `principal` | Address to demote. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`.

---

### Evaluator Management

#### `add-evaluator`

```clarity
(define-public (add-evaluator (evaluator principal)) ...)
```

Grants evaluation privileges to `evaluator`. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `evaluator` | `principal` | Address to authorize as an evaluator. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`.

---

#### `remove-evaluator`

```clarity
(define-public (remove-evaluator (evaluator principal)) ...)
```

Revokes evaluation privileges from `evaluator`. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `evaluator` | `principal` | Address to deauthorize. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`.

---

### Ratifier Management

#### `add-ratifier`

```clarity
(define-public (add-ratifier (ratifier principal)) ...)
```

Grants ratification voting rights to `ratifier`. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `ratifier` | `principal` | Address to authorize as a ratifier. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`.

---

#### `remove-ratifier`

```clarity
(define-public (remove-ratifier (ratifier principal)) ...)
```

Revokes ratification voting rights from `ratifier`. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `ratifier` | `principal` | Address to deauthorize. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`.

---

### Supplier Registration

#### `register-supplier`

```clarity
(define-public (register-supplier
    (name         (string-ascii 80))
    (category     (string-ascii 40))
    (metadata-url (string-ascii 200))) ...)
```

Allows any principal to self-register as a supplier. The registration begins in `PENDING` status and must be approved by an admin before the supplier can bid. Each principal may register only once.

| Parameter | Type | Description |
|---|---|---|
| `name` | `(string-ascii 80)` | Human-readable supplier name; must be non-empty. |
| `category` | `(string-ascii 40)` | Industry or service category. |
| `metadata-url` | `(string-ascii 200)` | URL pointing to off-chain supplier documentation or profile. |

Returns `(ok supplier-id)` on success. Errors: `ERR-ALREADY-EXISTS`, `ERR-INVALID-PARAMS`.

---

#### `approve-supplier`

```clarity
(define-public (approve-supplier (supplier-id uint)) ...)
```

Transitions a `PENDING` supplier to `APPROVED`, making them eligible to submit bids. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `supplier-id` | `uint` | Numeric identifier of the supplier to approve. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`.

---

#### `reject-supplier`

```clarity
(define-public (reject-supplier (supplier-id uint)) ...)
```

Transitions a supplier to `REJECTED` from any status other than `APPROVED`. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `supplier-id` | `uint` | Numeric identifier of the supplier to reject. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`.

---

#### `suspend-supplier`

```clarity
(define-public (suspend-supplier (supplier-id uint)) ...)
```

Transitions an `APPROVED` supplier to `SUSPENDED`, barring them from submitting new bids. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `supplier-id` | `uint` | Numeric identifier of the supplier to suspend. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`.

---

#### `update-supplier-metadata`

```clarity
(define-public (update-supplier-metadata (metadata-url (string-ascii 200))) ...)
```

Allows a registered supplier to update their own off-chain metadata URL. Only the supplier principal associated with the calling address may call this function.

| Parameter | Type | Description |
|---|---|---|
| `metadata-url` | `(string-ascii 200)` | New URL for off-chain supplier documentation. |

Returns `(ok true)` on success. Errors: `ERR-NOT-FOUND`.

---

### Procurement Management

#### `create-procurement`

```clarity
(define-public (create-procurement
    (title         (string-ascii 120))
    (description   (string-ascii 500))
    (category      (string-ascii 40))
    (budget        uint)
    (bid-deadline  uint)
    (eval-deadline uint)
    (metadata-url  (string-ascii 200))) ...)
```

Creates a new procurement record in `DRAFT` status. Deadlines are specified as absolute Stacks block heights. The bid deadline must be in the future and the evaluation deadline must be after the bid deadline. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `title` | `(string-ascii 120)` | Short title for the procurement; must be non-empty. |
| `description` | `(string-ascii 500)` | Detailed description of requirements. |
| `category` | `(string-ascii 40)` | Procurement category or commodity code. |
| `budget` | `uint` | Maximum budget in microSTX or relevant unit; must be greater than zero. |
| `bid-deadline` | `uint` | Block height after which bid submission closes; must be in the future. |
| `eval-deadline` | `uint` | Block height after which evaluations close; must exceed `bid-deadline`. |
| `metadata-url` | `(string-ascii 200)` | URL to off-chain tender documents or specifications. |

Returns `(ok procurement-id)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-INVALID-PARAMS`.

---

#### `open-procurement`

```clarity
(define-public (open-procurement (procurement-id uint)) ...)
```

Transitions a `DRAFT` procurement to `OPEN`, allowing approved suppliers to submit bids. The bid deadline must not have already passed. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement to open. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`, `ERR-DEADLINE-PASSED`.

---

#### `cancel-procurement`

```clarity
(define-public (cancel-procurement (procurement-id uint)) ...)
```

Cancels a procurement that is in `DRAFT`, `OPEN`, or `EVALUATING` status. Once cancelled, no further bids, evaluations, or award actions can be taken. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement to cancel. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`.

---

#### `start-evaluation`

```clarity
(define-public (start-evaluation (procurement-id uint)) ...)
```

Transitions an `OPEN` procurement to `EVALUATING`. The current block height must be at or beyond the bid deadline, and at least one bid must have been submitted. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement to move to evaluation. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`, `ERR-DEADLINE-NOT-PASSED`, `ERR-NO-BIDS`.

---

### Bid Submission

#### `submit-bid`

```clarity
(define-public (submit-bid
    (procurement-id uint)
    (amount         uint)
    (proposal-url   (string-ascii 200))) ...)
```

Submits a bid on behalf of the calling principal's registered supplier identity. The caller must be an `APPROVED` supplier, the procurement must be in `OPEN` status, the current block must be before the bid deadline, and the supplier must not have already submitted a bid for this procurement.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement to bid on. |
| `amount` | `uint` | Bid price in microSTX or the relevant unit; must be greater than zero. |
| `proposal-url` | `(string-ascii 200)` | URL to the off-chain bid proposal document. |

Returns `(ok true)` on success. Errors: `ERR-NOT-FOUND`, `ERR-SUPPLIER-NOT-APPROVED`, `ERR-BID-CLOSED`, `ERR-DEADLINE-PASSED`, `ERR-INVALID-PARAMS`, `ERR-ALREADY-EXISTS`.

---

### Bid Evaluation

#### `evaluate-bid`

```clarity
(define-public (evaluate-bid
    (procurement-id   uint)
    (supplier-id      uint)
    (technical-score  uint)
    (financial-score  uint)
    (compliance-score uint)
    (notes            (string-ascii 300))) ...)
```

Records an individual evaluation for a specific bid. Each score must be in the range 0–100. An evaluator may only evaluate a given bid once. The procurement must be in `EVALUATING` status and the current block must be at or before the evaluation deadline. Caller must be an authorized evaluator.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement containing the bid. |
| `supplier-id` | `uint` | Identifier of the supplier whose bid is being evaluated. |
| `technical-score` | `uint` | Score for technical quality; range 0–100. |
| `financial-score` | `uint` | Score for financial competitiveness; range 0–100. |
| `compliance-score` | `uint` | Score for compliance with requirements; range 0–100. |
| `notes` | `(string-ascii 300)` | Evaluator comments or justification. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`, `ERR-DEADLINE-PASSED`, `ERR-INVALID-PARAMS`, `ERR-ALREADY-VOTED`.

---

### Award Selection

#### `select-winner`

```clarity
(define-public (select-winner
    (procurement-id      uint)
    (winning-supplier-id uint)) ...)
```

Proposes a winning supplier for the procurement. The referenced bid must exist. This sets the `awarded-to` field on the procurement and marks the bid's `is-winner` flag, but the award is not finalized until `finalize-ratification` succeeds. The procurement must be in `EVALUATING` status. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement for which a winner is being proposed. |
| `winning-supplier-id` | `uint` | Supplier identifier of the proposed award recipient. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`.

---

### Ratification

#### `vote-ratification`

```clarity
(define-public (vote-ratification (procurement-id uint) (vote uint)) ...)
```

Casts an approve (`u1`) or reject (`u2`) vote on the proposed award for a procurement. A winner must have been proposed and the award must not already be ratified. Each ratifier may vote once per procurement. The procurement must remain in `EVALUATING` status. Caller must be an authorized ratifier.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement being voted on. |
| `vote` | `uint` | `u1` to approve, `u2` to reject. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`, `ERR-ALREADY-RATIFIED`, `ERR-INVALID-PARAMS`, `ERR-ALREADY-VOTED`.

---

#### `finalize-ratification`

```clarity
(define-public (finalize-ratification (procurement-id uint)) ...)
```

Finalizes the ratification process, transitioning the procurement to `AWARDED` status. Requires that the approve vote count is at or above `RATIFICATION-QUORUM` (currently 3) and that approvals strictly outnumber rejections. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement to finalize. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`, `ERR-ALREADY-RATIFIED`, `ERR-QUORUM-NOT-MET`.

---

#### `reject-award`

```clarity
(define-public (reject-award (procurement-id uint)) ...)
```

Nullifies the proposed award, clearing the `awarded-to` field and unsetting the winning bid flag. The procurement remains in `EVALUATING` status so that a new winner can be selected. The award must not have been ratified yet. Caller must be an admin.

| Parameter | Type | Description |
|---|---|---|
| `procurement-id` | `uint` | Identifier of the procurement whose proposed award is being rejected. |

Returns `(ok true)` on success. Errors: `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-INVALID-STATUS`, `ERR-ALREADY-RATIFIED`.

---

### Read-Only Functions

All read-only functions are free to call and do not require any specific role.

#### `get-procurement`

```clarity
(define-read-only (get-procurement (procurement-id uint)) ...)
```

Returns the full procurement record for the given ID, or `none` if not found.

---

#### `get-supplier`

```clarity
(define-read-only (get-supplier (supplier-id uint)) ...)
```

Returns the full supplier record for the given numeric supplier ID, or `none` if not found.

---

#### `get-supplier-by-address`

```clarity
(define-read-only (get-supplier-by-address (addr principal)) ...)
```

Returns the supplier record associated with the given principal address, or `none` if the address has not registered.

---

#### `get-bid`

```clarity
(define-read-only (get-bid (procurement-id uint) (supplier-id uint)) ...)
```

Returns the bid record for the given procurement and supplier combination, or `none` if no bid exists.

---

#### `get-evaluation`

```clarity
(define-read-only (get-evaluation
    (procurement-id uint)
    (supplier-id    uint)
    (evaluator      principal)) ...)
```

Returns the evaluation record submitted by a specific evaluator for a specific bid, or `none` if none exists.

---

#### `get-evaluation-totals`

```clarity
(define-read-only (get-evaluation-totals (procurement-id uint) (supplier-id uint)) ...)
```

Returns the accumulated evaluation totals for a bid, including the sum of each score dimension and the number of evaluators who have scored it.

---

#### `get-average-composite-score`

```clarity
(define-read-only (get-average-composite-score (procurement-id uint) (supplier-id uint)) ...)
```

Returns `(some score)` containing the weighted composite score averaged across all evaluators, or `none` if no evaluations have been submitted yet. The score is computed as `(total_technical * 40 + total_financial * 40 + total_compliance * 20) / evaluator_count`.

---

#### `get-ratification-tally`

```clarity
(define-read-only (get-ratification-tally (procurement-id uint)) ...)
```

Returns the current ratification vote tally for a procurement, including approve count, reject count, and total votes cast.

---

#### `get-ratification-vote`

```clarity
(define-read-only (get-ratification-vote (procurement-id uint) (ratifier principal)) ...)
```

Returns the vote (`u1` approve or `u2` reject) cast by a specific ratifier for a procurement, or `none` if they have not yet voted.

---

#### `get-procurement-bid-count`

```clarity
(define-read-only (get-procurement-bid-count (procurement-id uint)) ...)
```

Returns the total number of bids submitted for the given procurement.

---

#### `get-bidder-at-index`

```clarity
(define-read-only (get-bidder-at-index (procurement-id uint) (index uint)) ...)
```

Returns the supplier ID of the bidder at the given zero-based insertion index for a procurement. Use in conjunction with `get-procurement-bid-count` to enumerate all bidders.

---

#### `get-procurement-nonce`

```clarity
(define-read-only (get-procurement-nonce) ...)
```

Returns the current procurement nonce, which equals the ID of the most recently created procurement.

---

#### `get-supplier-nonce`

```clarity
(define-read-only (get-supplier-nonce) ...)
```

Returns the current supplier nonce, which equals the ID of the most recently registered supplier.

---

#### `is-admin-check`

```clarity
(define-read-only (is-admin-check (user principal)) ...)
```

Returns `true` if the given principal has admin privileges, otherwise `false`.

---

#### `is-evaluator-check`

```clarity
(define-read-only (is-evaluator-check (user principal)) ...)
```

Returns `true` if the given principal is an authorized evaluator, otherwise `false`.

---

#### `is-ratifier-check`

```clarity
(define-read-only (is-ratifier-check (user principal)) ...)
```

Returns `true` if the given principal is an authorized ratifier, otherwise `false`.

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0.0 or later
- [Node.js](https://nodejs.org/) v18 or later (required for Clarinet's test runner)
- [Git](https://git-scm.com/)

### Install Clarinet

Using Homebrew on macOS:

```bash
brew install clarinet
```

Using the install script on Linux or macOS:

```bash
curl -L https://github.com/hirosystems/clarinet/releases/latest/download/clarinet-linux-x64.tar.gz | tar xz
sudo mv clarinet /usr/local/bin
```

On Windows, download the latest `.msi` installer from the [Clarinet releases page](https://github.com/hirosystems/clarinet/releases).

Verify the installation:

```bash
clarinet --version
```

### Clone the Repository

```bash
git clone https://github.com/your-org/bidring.git
cd bidring
```

### Project Structure

```
bidring/
├── Clarinet.toml
├── contracts/
│   └── bidring.clar
├── tests/
│   └── bidring.test.ts
└── settings/
    ├── Devnet.toml
    ├── Testnet.toml
    └── Mainnet.toml
```

### Initialize a New Clarinet Project (if starting from scratch)

```bash
clarinet new bidring
cd bidring
clarinet contract new bidring
```

Copy the contract source into `contracts/bidring.clar`.

### Check the Contract

```bash
clarinet check
```

This performs static analysis and type-checking on the Clarity source. All checks must pass before proceeding.

---

## Running Tests

Clarinet uses Deno-based unit tests written in TypeScript.

Run the full test suite:

```bash
clarinet test
```

Run a specific test file:

```bash
clarinet test tests/bidring.test.ts
```

To open an interactive REPL session for manual testing against a local simulated chain:

```bash
clarinet console
```

Within the console you can call any public or read-only function directly:

```clarity
(contract-call? .bidring register-supplier "Acme Corp" "construction" "https://acme.example/profile")
(contract-call? .bidring approve-supplier u1)
```

---

## Deployment

### Configure Network Settings

Edit the appropriate settings file under `settings/` to configure deployer accounts and node endpoints.

For testnet (`settings/Testnet.toml`), set your deployer mnemonic:

```toml
[network]
name = "testnet"
node_rpc_address = "https://api.testnet.hiro.so"

[accounts.deployer]
mnemonic = "your twelve word mnemonic phrase goes here replace with your own"
```

### Deploy to Testnet

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

Clarinet will display the deployment plan, including the contract address, before prompting for confirmation.

### Deploy to Mainnet

Generate and review the deployment plan first:

```bash
clarinet deployments generate --mainnet
```

Inspect the generated deployment plan file under `deployments/` to verify all contract addresses, transaction fees, and deployment order before proceeding.

Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

### Post-Deployment Initialization

The contract automatically bootstraps the deployer address as the first admin at initialization (the final line of the contract sets `admins[CONTRACT-OWNER] = true`). No separate initialization transaction is required.

After deployment, complete the following steps before going live:

1. **Add additional admins** — Call `add-admin` for any additional organizational administrators.

2. **Add evaluators** — Call `add-evaluator` for each principal that will be authorized to score bids.

3. **Add ratifiers** — Call `add-ratifier` for each principal that will vote on award ratification. Ensure at least `RATIFICATION-QUORUM` (3) ratifiers are registered to allow awards to be finalized.

4. **Verify role assignments** — Use `is-admin-check`, `is-evaluator-check`, and `is-ratifier-check` to confirm all principals are correctly registered before accepting supplier registrations or creating procurements.

### Verify Deployment

Retrieve the contract information using the Stacks API or Hiro Explorer:

```bash
curl https://api.testnet.hiro.so/v2/contracts/interface/<deployer-address>.bidring
```

Confirm that all public functions and read-only functions appear in the response.

---

## Security Considerations

- **Role separation is critical.** Assign admin, evaluator, and ratifier roles to distinct principals or multisig wallets. Avoid assigning all roles to the same address, as this would allow a single actor to control the entire procurement pipeline.
- **Quorum configuration.** The `RATIFICATION-QUORUM` constant is set to 3 and is fixed at compile time. Ensure at least this many independent ratifiers are registered before creating procurements that will reach the award stage.
- **Deadline values are block heights, not timestamps.** Block times on Stacks average approximately 10 minutes but are not guaranteed. Plan bid and evaluation windows in terms of block counts with appropriate safety margins.
- **Off-chain documents are not verified.** Metadata URLs and proposal URLs stored in the contract are not fetched or verified on-chain. Consumers should treat these as pointers to documents whose integrity must be verified through off-chain means (e.g., content hashes stored alongside the URL).
- **Bid amounts are not escrowed.** The contract records bid amounts as declared integers but does not hold or transfer any STX. Payment settlement upon award must be handled through a separate mechanism or an accompanying contract.
- **Re-evaluation after award rejection.** When `reject-award` is called, ratification vote counts are not reset. A new `select-winner` call followed by new ratification votes will accumulate on top of existing tallies. Governance processes should account for this if re-selection is anticipated.
- **Supplier one-bid-per-procurement rule.** The contract enforces that each supplier submits at most one bid per procurement. This is enforced by the `bids` map key structure and cannot be bypassed by the same principal.

---

## License

This project is released under the MIT License. See [LICENSE](./LICENSE) for full terms.