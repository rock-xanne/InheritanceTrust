# InheritanceTrust

A Clarity smart contract deployed on the Stacks blockchain that implements a multi-signature estate trust. The grantor (trust creator) deposits STX, registers executors and beneficiaries, and configures an approval threshold. Any disbursement from the trust requires that threshold of approvals from registered members before funds are released.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
- [Error Reference](#error-reference)
- [Contract Functions](#contract-functions)
  - [Initialization](#initialization)
  - [Executor Management](#executor-management)
  - [Beneficiary Management](#beneficiary-management)
  - [Trust Configuration](#trust-configuration)
  - [Deposits](#deposits)
  - [Proposals](#proposals)
  - [Read-Only Getters](#read-only-getters)
- [Trust Lifecycle](#trust-lifecycle)
- [Installation](#installation)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [Security Considerations](#security-considerations)

---

## Overview

InheritanceTrust models a legal estate trust on-chain. The grantor configures the trust during a setup phase, then locks it to freeze configuration and enter distribution mode. Once locked, disbursements proceed through a proposal-and-approval workflow. A disbursement proposal must collect a configurable number of approvals from registered executors or beneficiaries before any member or the grantor can execute the transfer.

---

## Features

- **Multi-signature disbursements** - Configurable approval threshold must be met before any STX is transferred.
- **Two-phase lifecycle** - A setup phase for configuration and a locked distribution phase.
- **Executor and beneficiary roles** - Executors carry administrative weight; beneficiaries hold percentage-based shares (or discretionary entitlements).
- **Proposal workflow** - Disbursements are proposed, approved or revoked individually, and executed only when the threshold is satisfied.
- **Proposal expiry** - Every proposal carries a block-height expiry, defaulting to approximately seven days.
- **Executor-only proposal mode** - Optionally restrict who may submit proposals to executors and the grantor.
- **Pre- and post-lock deposits** - Anyone may fund the trust before it is locked; only executors and the grantor may top it up after locking.
- **Transparent audit trail** - All proposals, approvals, and disbursements are recorded on-chain and queryable via read-only functions.
- **Member cap** - A combined maximum of twenty executors and beneficiaries prevents unbounded storage growth.

---

## Architecture

```
Grantor
  |
  |-- initialize()          Set threshold and proposal mode
  |-- add-executor()        Register executor addresses
  |-- add-beneficiary()     Register beneficiary addresses with optional share
  |-- deposit()             Fund the trust (pre-lock)
  |-- lock-trust()          Freeze configuration, enter distribution mode
  |
  +-- (locked) ----------------------------------------------------------------
        |
        Proposer (executor | beneficiary | grantor depending on mode)
          |-- propose-disbursement()    Create a pending proposal
          |
        Members (executors + beneficiaries)
          |-- approve-proposal()        Cast an approval
          |-- revoke-approval()         Withdraw an approval
          |
        Any member or grantor
          |-- execute-proposal()        Transfer STX when threshold is met
          |-- cancel-proposal()         Cancel before execution
```

---

## Error Reference

| Code | Constant | Description |
|------|----------|-------------|
| u100 | ERR-NOT-AUTHORIZED | Caller does not have permission for this action |
| u101 | ERR-ALREADY-INITIALIZED | `initialize` has already been called |
| u102 | ERR-NOT-INITIALIZED | Contract has not been initialized yet |
| u103 | ERR-INVALID-THRESHOLD | Threshold must be at least 1 |
| u104 | ERR-ALREADY-MEMBER | Address is already a registered executor or beneficiary |
| u105 | ERR-NOT-MEMBER | Address is not a registered member |
| u106 | ERR-MAX-MEMBERS-REACHED | Combined member count would exceed 20 |
| u107 | ERR-PROPOSAL-NOT-FOUND | No proposal exists with the given ID |
| u108 | ERR-PROPOSAL-ALREADY-EXISTS | Reserved for future use |
| u109 | ERR-ALREADY-APPROVED | Caller has already approved this proposal |
| u110 | ERR-ALREADY-EXECUTED | Proposal has already been executed |
| u111 | ERR-ALREADY-CANCELLED | Proposal has already been cancelled |
| u112 | ERR-THRESHOLD-NOT-MET | Approval count is below the configured threshold |
| u113 | ERR-INSUFFICIENT-BALANCE | Trust does not hold enough STX |
| u114 | ERR-TRANSFER-FAILED | STX transfer failed at the Stacks layer |
| u115 | ERR-INVALID-AMOUNT | Amount is zero or share exceeds 100 |
| u116 | ERR-TRUST-LOCKED | Action is not permitted after the trust is locked |
| u117 | ERR-TRUST-NOT-LOCKED | Action requires the trust to be in locked mode |
| u118 | ERR-PROPOSAL-EXPIRED | Proposal has passed its expiry block |
| u119 | ERR-INVALID-EXPIRY | Expiry is below the minimum of 6 blocks |
| u120 | ERR-ZERO-ADDRESS | Recipient or member address is not permitted |

---

## Contract Functions

### Initialization

#### `initialize`

```clarity
(initialize (threshold uint) (exec-only bool)) -> (response bool uint)
```

Must be called exactly once by the contract deployer before any other action. Sets the approval threshold and the proposal permission mode.

| Parameter | Type | Description |
|-----------|------|-------------|
| threshold | uint | Number of approvals required to execute a disbursement (minimum 1) |
| exec-only | bool | When `true`, only executors and the grantor may submit proposals |

- Caller must be the contract deployer (`CONTRACT-OWNER`).
- Returns `(ok true)` on success.

---

### Executor Management

#### `add-executor`

```clarity
(add-executor (addr principal)) -> (response bool uint)
```

Registers a principal as an executor. Executors participate in approvals and, depending on configuration, may submit proposals.

| Parameter | Type | Description |
|-----------|------|-------------|
| addr | principal | Stacks address to register as executor |

- Only the grantor may call this function.
- Must be called before the trust is locked.
- The address must not already be an executor or be the grantor.
- Combined member count must remain below 20.

#### `remove-executor`

```clarity
(remove-executor (addr principal)) -> (response bool uint)
```

Deactivates an existing executor. The executor record is retained with `active: false`.

| Parameter | Type | Description |
|-----------|------|-------------|
| addr | principal | Stacks address of the executor to remove |

- Only the grantor may call this function.
- Must be called before the trust is locked.

---

### Beneficiary Management

#### `add-beneficiary`

```clarity
(add-beneficiary (addr principal) (share uint)) -> (response bool uint)
```

Registers a principal as a beneficiary with an optional allocation share.

| Parameter | Type | Description |
|-----------|------|-------------|
| addr | principal | Stacks address to register as beneficiary |
| share | uint | Percentage share (0-100). Use 0 for fully discretionary entitlement |

- Only the grantor may call this function.
- Must be called before the trust is locked.
- The address must not already be a beneficiary or be the grantor.
- Combined member count must remain below 20.

#### `remove-beneficiary`

```clarity
(remove-beneficiary (addr principal)) -> (response bool uint)
```

Deactivates an existing beneficiary. The record is retained with `active: false`.

| Parameter | Type | Description |
|-----------|------|-------------|
| addr | principal | Stacks address of the beneficiary to remove |

- Only the grantor may call this function.
- Must be called before the trust is locked.

#### `update-beneficiary-share`

```clarity
(update-beneficiary-share (addr principal) (new-share uint)) -> (response bool uint)
```

Updates the percentage share of an active beneficiary.

| Parameter | Type | Description |
|-----------|------|-------------|
| addr | principal | Stacks address of the beneficiary |
| new-share | uint | New percentage share (0-100) |

- Only the grantor may call this function.
- Must be called before the trust is locked.
- The beneficiary must currently be active.

---

### Trust Configuration

#### `set-threshold`

```clarity
(set-threshold (new-threshold uint)) -> (response bool uint)
```

Updates the number of approvals required to execute a disbursement.

| Parameter | Type | Description |
|-----------|------|-------------|
| new-threshold | uint | New approval threshold (minimum 1) |

- Only the grantor may call this function.
- Must be called before the trust is locked.

#### `set-executor-only-proposals`

```clarity
(set-executor-only-proposals (exec-only bool)) -> (response bool uint)
```

Toggles whether only executors and the grantor may submit disbursement proposals.

| Parameter | Type | Description |
|-----------|------|-------------|
| exec-only | bool | `true` restricts proposals to executors and grantor; `false` allows all members |

- Only the grantor may call this function.
- Must be called before the trust is locked.

#### `lock-trust`

```clarity
(lock-trust) -> (response bool uint)
```

Permanently freezes trust configuration and transitions the trust into distribution mode. Records the current block height. This action is irreversible.

- Only the grantor may call this function.
- May only be called once.
- After locking, executor and beneficiary management functions are disabled.

---

### Deposits

#### `deposit`

```clarity
(deposit (amount uint)) -> (response bool uint)
```

Transfers STX from the caller into the trust contract before it is locked. Any principal may call this function.

| Parameter | Type | Description |
|-----------|------|-------------|
| amount | uint | Micro-STX to deposit (must be greater than 0) |

- Trust must not yet be locked.

#### `deposit-locked`

```clarity
(deposit-locked (amount uint)) -> (response bool uint)
```

Transfers additional STX into the trust after it has been locked. Used for top-ups during distribution.

| Parameter | Type | Description |
|-----------|------|-------------|
| amount | uint | Micro-STX to deposit (must be greater than 0) |

- Trust must be locked.
- Only executors and the grantor may call this function.

---

### Proposals

#### `propose-disbursement`

```clarity
(propose-disbursement
  (recipient principal)
  (amount uint)
  (memo (string-ascii 256))
  (expiry-blocks uint)
) -> (response uint uint)
```

Creates a new disbursement proposal. Returns the numeric proposal ID on success.

| Parameter | Type | Description |
|-----------|------|-------------|
| recipient | principal | Address that will receive the STX if the proposal is executed |
| amount | uint | Micro-STX to disburse (must be greater than 0 and within current trust balance) |
| memo | string-ascii 256 | Human-readable reason for the disbursement |
| expiry-blocks | uint | Blocks until the proposal expires. Pass 0 to use the default (~7 days / 1008 blocks) |

- Caller must be an authorized proposer (executor, beneficiary, or grantor depending on mode).
- Minimum expiry is 6 blocks.
- Recipient must not be the contract itself.

#### `approve-proposal`

```clarity
(approve-proposal (proposal-id uint)) -> (response bool uint)
```

Records the caller's approval of a pending disbursement proposal.

| Parameter | Type | Description |
|-----------|------|-------------|
| proposal-id | uint | ID of the proposal to approve |

- Caller must be a registered executor or beneficiary.
- Proposal must be open, not executed, not cancelled, and not expired.
- Each address may approve a given proposal only once.

#### `revoke-approval`

```clarity
(revoke-approval (proposal-id uint)) -> (response bool uint)
```

Withdraws a previously cast approval before the proposal is executed.

| Parameter | Type | Description |
|-----------|------|-------------|
| proposal-id | uint | ID of the proposal to revoke approval for |

- Caller must have previously approved the proposal.
- Proposal must not be executed or cancelled.

#### `execute-proposal`

```clarity
(execute-proposal (proposal-id uint)) -> (response bool uint)
```

Executes a proposal that has met the approval threshold, transferring STX to the recipient.

| Parameter | Type | Description |
|-----------|------|-------------|
| proposal-id | uint | ID of the proposal to execute |

- Caller must be a registered member or the grantor.
- Proposal must meet the approval threshold and not be expired, executed, or cancelled.
- Trust must hold sufficient balance to cover the disbursement.

#### `cancel-proposal`

```clarity
(cancel-proposal (proposal-id uint)) -> (response bool uint)
```

Cancels an open proposal, preventing future execution.

| Parameter | Type | Description |
|-----------|------|-------------|
| proposal-id | uint | ID of the proposal to cancel |

- Caller must be the original proposer, any executor, or the grantor.
- Proposal must not already be executed or cancelled.

---

### Read-Only Getters

#### `get-trust-info`

```clarity
(get-trust-info) -> { initialized: bool, grantor: principal, trust-balance: uint, approval-threshold: uint, executor-count: uint, beneficiary-count: uint, proposal-nonce: uint, executor-only-proposals: bool, trust-locked: bool, lock-height: uint, total-disbursed: uint, current-block: uint }
```

Returns a snapshot of all top-level trust state variables in a single call.

#### `get-executor`

```clarity
(get-executor (addr principal)) -> (optional { active: bool, added-at: uint })
```

Returns the executor record for `addr`, or `none` if the address was never registered.

#### `get-beneficiary`

```clarity
(get-beneficiary (addr principal)) -> (optional { active: bool, share: uint, added-at: uint })
```

Returns the beneficiary record for `addr`, or `none` if never registered.

#### `get-proposal`

```clarity
(get-proposal (proposal-id uint)) -> (optional { proposer: principal, recipient: principal, amount: uint, memo: string-ascii, approval-count: uint, executed: bool, cancelled: bool, created-at: uint, expires-at: uint, executed-at: uint })
```

Returns the full proposal record for the given ID, or `none` if it does not exist.

#### `get-approval`

```clarity
(get-approval (proposal-id uint) (approver principal)) -> (optional { approved: bool, approved-at: uint })
```

Returns the approval record for a specific proposal and approver address.

#### `has-approved`

```clarity
(has-approved (proposal-id uint) (approver principal)) -> bool
```

Returns `true` if the given address currently has an active approval on the proposal.

#### `is-proposal-executable`

```clarity
(is-proposal-executable (proposal-id uint)) -> bool
```

Returns `true` when a proposal is open, unexpired, meets the approval threshold, and the trust holds sufficient balance. Useful for off-chain polling before calling `execute-proposal`.

#### `get-approvals-needed`

```clarity
(get-approvals-needed (proposal-id uint)) -> uint
```

Returns the number of additional approvals required before the proposal may be executed. Returns `0` if the threshold is already met or the proposal does not exist.

#### `check-member`

```clarity
(check-member (addr principal)) -> { is-executor: bool, is-beneficiary: bool, is-grantor: bool }
```

Returns all three role flags for an address in a single call. Useful for frontend role checks.

---

## Trust Lifecycle

```
[Deployed] --> initialize() --> [Initialized / Setup Phase]
                                  |
                                  |  add-executor()
                                  |  add-beneficiary()
                                  |  set-threshold()
                                  |  set-executor-only-proposals()
                                  |  deposit()
                                  |
                               lock-trust() --> [Locked / Distribution Phase]
                                                  |
                                                  |  deposit-locked()       (grantor / executors)
                                                  |  propose-disbursement() (authorized proposers)
                                                  |  approve-proposal()     (members)
                                                  |  revoke-approval()      (members)
                                                  |  execute-proposal()     (members / grantor)
                                                  |  cancel-proposal()      (proposer / executors / grantor)
```

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for testing with Vitest)
- A Stacks wallet with STX for mainnet or testnet deployment

### Install Clarinet

**macOS via Homebrew**

```bash
brew install clarinet
```

**Linux / Windows via cargo**

```bash
cargo install clarinet
```

**Verify installation**

```bash
clarinet --version
```

### Clone and Set Up the Project

```bash
git clone <repository-url>
cd inheritance-trust
clarinet check
```

`clarinet check` compiles all Clarity contracts and reports any syntax or type errors.

---

## Deployment

### Local Development (Clarinet Console)

Start an in-process Stacks node with Clarinet's built-in devnet:

```bash
clarinet console
```

Within the console, deploy and interact immediately:

```clarity
;; Initialize with threshold=2, executor-only proposals disabled
(contract-call? .inheritance-trust initialize u2 false)

;; Add an executor
(contract-call? .inheritance-trust add-executor 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM)

;; Add a beneficiary with 50% share
(contract-call? .inheritance-trust add-beneficiary 'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG u50)

;; Deposit 1,000,000 micro-STX (1 STX)
(contract-call? .inheritance-trust deposit u1000000)

;; Lock the trust
(contract-call? .inheritance-trust lock-trust)
```

### Testnet Deployment

1. Configure your testnet account in `settings/Testnet.toml` with your mnemonic or private key.

2. Deploy using the Clarinet CLI:

```bash
clarinet deployments apply --devnet
```

For testnet:

```bash
clarinet deployments apply --testnet
```

3. Verify the deployment by checking the contract on the [Stacks Explorer](https://explorer.stacks.co/?chain=testnet).

### Mainnet Deployment

1. Ensure `settings/Mainnet.toml` references a funded wallet.

2. Run a dry-run first to estimate fees:

```bash
clarinet deployments apply --mainnet --dry-run
```

3. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

4. Record the deployed contract address and confirm the transaction on the [Stacks Explorer](https://explorer.stacks.co/).

### Post-Deployment Checklist

- [ ] Call `initialize` with the intended threshold and proposal mode.
- [ ] Register all executors via `add-executor`.
- [ ] Register all beneficiaries via `add-beneficiary` with appropriate shares.
- [ ] Verify configuration with `get-trust-info` and `check-member`.
- [ ] Fund the trust via `deposit`.
- [ ] Call `lock-trust` to freeze configuration and begin distribution.

---

## Usage Examples

### Submit and Execute a Disbursement

```clarity
;; Proposer submits a disbursement proposal for 500,000 micro-STX
(contract-call? .inheritance-trust propose-disbursement
  'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG  ;; recipient
  u500000                                         ;; amount in micro-STX
  "Monthly living expenses - March 2026"          ;; memo
  u0                                              ;; use default expiry (~7 days)
)
;; Returns (ok u1) -- proposal ID is 1

;; Executor approves
(contract-call? .inheritance-trust approve-proposal u1)

;; Second member approves (threshold of 2 is now met)
(contract-call? .inheritance-trust approve-proposal u1)

;; Check readiness before executing
(contract-call? .inheritance-trust is-proposal-executable u1)
;; Returns true

;; Execute the disbursement
(contract-call? .inheritance-trust execute-proposal u1)
```

### Check Remaining Approvals

```clarity
(contract-call? .inheritance-trust get-approvals-needed u1)
;; Returns u0 when threshold is met, or the remaining count
```

### Query Trust State

```clarity
(contract-call? .inheritance-trust get-trust-info)
(contract-call? .inheritance-trust check-member 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM)
(contract-call? .inheritance-trust get-proposal u1)
```

---

## Security Considerations

- **Initialization is one-time and restricted.** Only the contract deployer (`CONTRACT-OWNER`) may call `initialize`. This prevents a third party from claiming the grantor role after deployment.
- **Locking is irreversible.** Once `lock-trust` is called, no further changes to executors, beneficiaries, threshold, or proposal mode are possible. Review all configuration carefully before locking.
- **Threshold should not exceed member count.** If the threshold is set higher than the number of active members, proposals can never be executed. Set the threshold to a value that a quorum of members can realistically reach.
- **Proposal expiry prevents stale approvals.** Proposals expire after a configurable number of blocks. Expired proposals cannot be executed even if the threshold is met.
- **Approval revocation is available.** Members may revoke approvals at any time before execution, providing a mechanism to respond to changed circumstances.
- **The contract holds funds.** STX deposited via `deposit` or `deposit-locked` is transferred to the contract address and released only through executed proposals. Verify the contract is correctly deployed and initialized before sending significant funds.
- **Member address validation.** The grantor's own address cannot be registered as an executor or beneficiary, and the contract address cannot be set as a disbursement recipient.
- **Integer underflow protection.** Clarity's checked arithmetic prevents underflow on balance and approval-count decrements; transactions revert rather than wrap.