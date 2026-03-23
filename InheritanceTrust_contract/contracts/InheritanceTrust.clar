;; InheritanceTrust
;; Estate funds requiring approval from multiple beneficiaries or executors.
;; Supports multi-sig style approval for withdrawals, beneficiary management,
;; and executor oversight. The trust creator (grantor) deposits funds and
;; configures beneficiaries and executors. Disbursements require a threshold
;; of approvals before STX is released.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED          (err u100))
(define-constant ERR-ALREADY-INITIALIZED     (err u101))
(define-constant ERR-NOT-INITIALIZED         (err u102))
(define-constant ERR-INVALID-THRESHOLD       (err u103))
(define-constant ERR-ALREADY-MEMBER          (err u104))
(define-constant ERR-NOT-MEMBER              (err u105))
(define-constant ERR-MAX-MEMBERS-REACHED     (err u106))
(define-constant ERR-PROPOSAL-NOT-FOUND      (err u107))
(define-constant ERR-PROPOSAL-ALREADY-EXISTS (err u108))
(define-constant ERR-ALREADY-APPROVED        (err u109))
(define-constant ERR-ALREADY-EXECUTED        (err u110))
(define-constant ERR-ALREADY-CANCELLED       (err u111))
(define-constant ERR-THRESHOLD-NOT-MET       (err u112))
(define-constant ERR-INSUFFICIENT-BALANCE    (err u113))
(define-constant ERR-TRANSFER-FAILED         (err u114))
(define-constant ERR-INVALID-AMOUNT          (err u115))
(define-constant ERR-TRUST-LOCKED            (err u116))
(define-constant ERR-TRUST-NOT-LOCKED        (err u117))
(define-constant ERR-PROPOSAL-EXPIRED        (err u118))
(define-constant ERR-INVALID-EXPIRY          (err u119))
(define-constant ERR-ZERO-ADDRESS            (err u120))

;; Maximum number of executors + beneficiaries combined
(define-constant MAX-MEMBERS u20)

;; Minimum blocks a proposal must remain open before it can expire
(define-constant MIN-PROPOSAL-BLOCKS u6)

;; Default proposal expiry in blocks (~7 days at ~10 min/block)
(define-constant DEFAULT-EXPIRY-BLOCKS u1008)

;; ============================================================
;; Data Variables
;; ============================================================

;; Whether the trust has been initialized
(define-data-var initialized bool false)

;; The grantor (trust creator) - set at init
(define-data-var grantor principal CONTRACT-OWNER)

;; Total STX held in trust (micro-STX)
(define-data-var trust-balance uint u0)

;; Number of approvals required to execute a disbursement
(define-data-var approval-threshold uint u2)

;; Number of registered executors
(define-data-var executor-count uint u0)

;; Number of registered beneficiaries
(define-data-var beneficiary-count uint u0)

;; Running counter for proposal IDs
(define-data-var proposal-nonce uint u0)

;; When true, only executors (and grantor) may propose disbursements
(define-data-var executor-only-proposals bool false)

;; When true, the trust is "locked" - configuration is frozen
;; and the trust enters distribution mode
(define-data-var trust-locked bool false)

;; Block height at which the trust was locked
(define-data-var lock-height uint u0)

;; Total STX ever disbursed from the trust
(define-data-var total-disbursed uint u0)

;; ============================================================
;; Data Maps
;; ============================================================

;; Executor registry
(define-map executors
  { address: principal }
  { active: bool, added-at: uint }
)

;; Beneficiary registry: share is out of 100 (percentage), 0 = discretionary
(define-map beneficiaries
  { address: principal }
  { active: bool, share: uint, added-at: uint }
)

;; Disbursement proposals
(define-map proposals
  { id: uint }
  {
    proposer:       principal,
    recipient:      principal,
    amount:         uint,
    memo:           (string-ascii 256),
    approval-count: uint,
    executed:       bool,
    cancelled:      bool,
    created-at:     uint,
    expires-at:     uint,
    executed-at:    uint
  }
)

;; Tracks which principals have approved a given proposal
(define-map proposal-approvals
  { proposal-id: uint, approver: principal }
  { approved: bool, approved-at: uint }
)

;; ============================================================
;; Private Helpers
;; ============================================================

(define-private (is-executor (addr principal))
  (match (map-get? executors { address: addr })
    entry (get active entry)
    false
  )
)

(define-private (is-beneficiary (addr principal))
  (match (map-get? beneficiaries { address: addr })
    entry (get active entry)
    false
  )
)

(define-private (is-grantor (addr principal))
  (is-eq addr (var-get grantor))
)

(define-private (is-member (addr principal))
  (or (is-executor addr) (is-beneficiary addr))
)

(define-private (is-authorized-proposer (addr principal))
  (if (var-get executor-only-proposals)
    (or (is-executor addr) (is-grantor addr))
    (or (is-executor addr) (is-beneficiary addr) (is-grantor addr))
  )
)

(define-private (total-member-count)
  (+ (var-get executor-count) (var-get beneficiary-count))
)

;; ============================================================
;; Initialization
;; ============================================================

;; Initialize the trust. Must be called once by the contract deployer.
;; threshold   : number of approvals needed to execute a disbursement.
;; exec-only   : if true, only executors and the grantor may submit proposals.
(define-public (initialize
    (threshold uint)
    (exec-only bool)
  )
  (begin
    (asserts! (not (var-get initialized)) ERR-ALREADY-INITIALIZED)
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (>= threshold u1) ERR-INVALID-THRESHOLD)
    (var-set grantor tx-sender)
    (var-set approval-threshold threshold)
    (var-set executor-only-proposals exec-only)
    (var-set initialized true)
    (ok true)
  )
)

;; ============================================================
;; Executor Management
;; ============================================================

;; Add an executor. Only the grantor may do this before the trust is locked.
(define-public (add-executor (addr principal))
  (begin
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-grantor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (asserts! (not (is-eq addr (var-get grantor))) ERR-ZERO-ADDRESS)
    (asserts! (< (total-member-count) MAX-MEMBERS) ERR-MAX-MEMBERS-REACHED)
    (asserts! (not (is-executor addr)) ERR-ALREADY-MEMBER)
    (map-set executors
      { address: addr }
      { active: true, added-at: stacks-block-height }
    )
    (var-set executor-count (+ (var-get executor-count) u1))
    (ok true)
  )
)

;; Remove an executor. Only the grantor may do this before the trust is locked.
(define-public (remove-executor (addr principal))
  (let ((entry (unwrap! (map-get? executors { address: addr }) ERR-NOT-MEMBER)))
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-grantor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (asserts! (get active entry) ERR-NOT-MEMBER)
    (map-set executors
      { address: addr }
      { active: false, added-at: (get added-at entry) }
    )
    (var-set executor-count (- (var-get executor-count) u1))
    (ok true)
  )
)

;; ============================================================
;; Beneficiary Management
;; ============================================================

;; Add a beneficiary with an optional share (0-100; 0 = discretionary).
;; Only the grantor may do this before the trust is locked.
(define-public (add-beneficiary (addr principal) (share uint))
  (begin
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-grantor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (asserts! (not (is-eq addr (var-get grantor))) ERR-ZERO-ADDRESS)
    (asserts! (<= share u100) ERR-INVALID-AMOUNT)
    (asserts! (< (total-member-count) MAX-MEMBERS) ERR-MAX-MEMBERS-REACHED)
    (asserts! (not (is-beneficiary addr)) ERR-ALREADY-MEMBER)
    (map-set beneficiaries
      { address: addr }
      { active: true, share: share, added-at: stacks-block-height }
    )
    (var-set beneficiary-count (+ (var-get beneficiary-count) u1))
    (ok true)
  )
)

;; Remove a beneficiary. Only the grantor may do this before the trust is locked.
(define-public (remove-beneficiary (addr principal))
  (let ((entry (unwrap! (map-get? beneficiaries { address: addr }) ERR-NOT-MEMBER)))
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-grantor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (asserts! (get active entry) ERR-NOT-MEMBER)
    (map-set beneficiaries
      { address: addr }
      { active: false, share: (get share entry), added-at: (get added-at entry) }
    )
    (var-set beneficiary-count (- (var-get beneficiary-count) u1))
    (ok true)
  )
)

;; Update the allocation share for an active beneficiary.
;; Only the grantor may do this before the trust is locked.
(define-public (update-beneficiary-share (addr principal) (new-share uint))
  (let ((entry (unwrap! (map-get? beneficiaries { address: addr }) ERR-NOT-MEMBER)))
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-grantor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (asserts! (get active entry) ERR-NOT-MEMBER)
    (asserts! (<= new-share u100) ERR-INVALID-AMOUNT)
    (map-set beneficiaries
      { address: addr }
      { active: true, share: new-share, added-at: (get added-at entry) }
    )
    (ok true)
  )
)

;; ============================================================
;; Trust Configuration
;; ============================================================

;; Update the approval threshold. Only the grantor may do this before locking.
(define-public (set-threshold (new-threshold uint))
  (begin
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-grantor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (asserts! (>= new-threshold u1) ERR-INVALID-THRESHOLD)
    (var-set approval-threshold new-threshold)
    (ok true)
  )
)

;; Toggle executor-only proposal mode. Only the grantor may do this before locking.
(define-public (set-executor-only-proposals (exec-only bool))
  (begin
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-grantor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (var-set executor-only-proposals exec-only)
    (ok true)
  )
)

;; Lock the trust. Once locked, configuration is frozen and the trust
;; transitions into distribution mode. Only the grantor may lock.
(define-public (lock-trust)
  (begin
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-grantor tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (var-set trust-locked true)
    (var-set lock-height stacks-block-height)
    (ok true)
  )
)

;; ============================================================
;; Deposits
;; ============================================================

;; Deposit STX into the trust (pre-lock). Anyone may fund the trust
;; before it is locked.
(define-public (deposit (amount uint))
  (begin
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (not (var-get trust-locked)) ERR-TRUST-LOCKED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set trust-balance (+ (var-get trust-balance) amount))
    (ok true)
  )
)

;; Deposit STX after the trust is locked. Only executors and the grantor
;; may top up the trust once it is in distribution mode.
(define-public (deposit-locked (amount uint))
  (begin
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (var-get trust-locked) ERR-TRUST-NOT-LOCKED)
    (asserts! (or (is-grantor tx-sender) (is-executor tx-sender)) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set trust-balance (+ (var-get trust-balance) amount))
    (ok true)
  )
)

;; ============================================================
;; Proposals
;; ============================================================

;; Submit a disbursement proposal.
;;   recipient    - address that will receive the STX if approved
;;   amount       - micro-STX to disburse
;;   memo         - human-readable reason for the disbursement
;;   expiry-blocks - blocks until the proposal expires (0 = default ~7 days)
(define-public (propose-disbursement
    (recipient principal)
    (amount uint)
    (memo (string-ascii 256))
    (expiry-blocks uint)
  )
  (let (
      (proposal-id (+ (var-get proposal-nonce) u1))
      (expiry (if (is-eq expiry-blocks u0)
                DEFAULT-EXPIRY-BLOCKS
                expiry-blocks))
    )
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-authorized-proposer tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= amount (var-get trust-balance)) ERR-INSUFFICIENT-BALANCE)
    (asserts! (>= expiry MIN-PROPOSAL-BLOCKS) ERR-INVALID-EXPIRY)
    (asserts! (not (is-eq recipient (as-contract tx-sender))) ERR-ZERO-ADDRESS)
    (map-set proposals
      { id: proposal-id }
      {
        proposer:       tx-sender,
        recipient:      recipient,
        amount:         amount,
        memo:           memo,
        approval-count: u0,
        executed:       false,
        cancelled:      false,
        created-at:     stacks-block-height,
        expires-at:     (+ stacks-block-height expiry),
        executed-at:    u0
      }
    )
    (var-set proposal-nonce proposal-id)
    (ok proposal-id)
  )
)

;; Approve a disbursement proposal. Only registered members (executors or
;; beneficiaries) may approve.
(define-public (approve-proposal (proposal-id uint))
  (let (
      (proposal (unwrap! (map-get? proposals { id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
      (approval-key { proposal-id: proposal-id, approver: tx-sender })
    )
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (is-member tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (get executed proposal)) ERR-ALREADY-EXECUTED)
    (asserts! (not (get cancelled proposal)) ERR-ALREADY-CANCELLED)
    (asserts! (< stacks-block-height (get expires-at proposal)) ERR-PROPOSAL-EXPIRED)
    (asserts!
      (not (default-to false (get approved (map-get? proposal-approvals approval-key))))
      ERR-ALREADY-APPROVED
    )
    (map-set proposal-approvals
      approval-key
      { approved: true, approved-at: stacks-block-height }
    )
    (map-set proposals
      { id: proposal-id }
      (merge proposal { approval-count: (+ (get approval-count proposal) u1) })
    )
    (ok true)
  )
)

;; Revoke a previously given approval before a proposal is executed.
(define-public (revoke-approval (proposal-id uint))
  (let (
      (proposal  (unwrap! (map-get? proposals { id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
      (approval-key { proposal-id: proposal-id, approver: tx-sender })
      (approval  (unwrap! (map-get? proposal-approvals approval-key) ERR-NOT-MEMBER))
    )
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (get approved approval) ERR-NOT-MEMBER)
    (asserts! (not (get executed proposal)) ERR-ALREADY-EXECUTED)
    (asserts! (not (get cancelled proposal)) ERR-ALREADY-CANCELLED)
    (map-set proposal-approvals
      approval-key
      { approved: false, approved-at: u0 }
    )
    (map-set proposals
      { id: proposal-id }
      (merge proposal { approval-count: (- (get approval-count proposal) u1) })
    )
    (ok true)
  )
)

;; Execute a disbursement once the approval threshold is met.
;; Any member or the grantor may trigger execution.
(define-public (execute-proposal (proposal-id uint))
  (let (
      (proposal (unwrap! (map-get? proposals { id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
    )
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts! (or (is-member tx-sender) (is-grantor tx-sender)) ERR-NOT-AUTHORIZED)
    (asserts! (not (get executed proposal)) ERR-ALREADY-EXECUTED)
    (asserts! (not (get cancelled proposal)) ERR-ALREADY-CANCELLED)
    (asserts! (< stacks-block-height (get expires-at proposal)) ERR-PROPOSAL-EXPIRED)
    (asserts! (>= (get approval-count proposal) (var-get approval-threshold)) ERR-THRESHOLD-NOT-MET)
    (asserts! (>= (var-get trust-balance) (get amount proposal)) ERR-INSUFFICIENT-BALANCE)
    (try!
      (as-contract
        (stx-transfer? (get amount proposal) tx-sender (get recipient proposal))
      )
    )
    (var-set trust-balance (- (var-get trust-balance) (get amount proposal)))
    (var-set total-disbursed (+ (var-get total-disbursed) (get amount proposal)))
    (map-set proposals
      { id: proposal-id }
      (merge proposal { executed: true, executed-at: stacks-block-height })
    )
    (ok true)
  )
)

;; Cancel a proposal. The original proposer, any executor, or the grantor
;; may cancel a proposal that has not yet been executed.
(define-public (cancel-proposal (proposal-id uint))
  (let (
      (proposal (unwrap! (map-get? proposals { id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
    )
    (asserts! (var-get initialized) ERR-NOT-INITIALIZED)
    (asserts!
      (or
        (is-eq tx-sender (get proposer proposal))
        (is-executor tx-sender)
        (is-grantor tx-sender)
      )
      ERR-NOT-AUTHORIZED
    )
    (asserts! (not (get executed proposal)) ERR-ALREADY-EXECUTED)
    (asserts! (not (get cancelled proposal)) ERR-ALREADY-CANCELLED)
    (map-set proposals
      { id: proposal-id }
      (merge proposal { cancelled: true })
    )
    (ok true)
  )
)

;; ============================================================
;; Read-Only Getters
;; ============================================================

(define-read-only (get-trust-info)
  {
    initialized:             (var-get initialized),
    grantor:                 (var-get grantor),
    trust-balance:           (var-get trust-balance),
    approval-threshold:      (var-get approval-threshold),
    executor-count:          (var-get executor-count),
    beneficiary-count:       (var-get beneficiary-count),
    proposal-nonce:          (var-get proposal-nonce),
    executor-only-proposals: (var-get executor-only-proposals),
    trust-locked:            (var-get trust-locked),
    lock-height:             (var-get lock-height),
    total-disbursed:         (var-get total-disbursed),
    current-block:           stacks-block-height
  }
)

(define-read-only (get-executor (addr principal))
  (map-get? executors { address: addr })
)

(define-read-only (get-beneficiary (addr principal))
  (map-get? beneficiaries { address: addr })
)

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { id: proposal-id })
)

(define-read-only (get-approval (proposal-id uint) (approver principal))
  (map-get? proposal-approvals { proposal-id: proposal-id, approver: approver })
)

(define-read-only (has-approved (proposal-id uint) (approver principal))
  (default-to false
    (get approved
      (map-get? proposal-approvals { proposal-id: proposal-id, approver: approver })
    )
  )
)

;; Returns true when a proposal is open, meets the threshold, and the
;; contract holds enough balance to pay it out.
(define-read-only (is-proposal-executable (proposal-id uint))
  (match (map-get? proposals { id: proposal-id })
    proposal
      (and
        (not (get executed proposal))
        (not (get cancelled proposal))
        (< stacks-block-height (get expires-at proposal))
        (>= (get approval-count proposal) (var-get approval-threshold))
        (>= (var-get trust-balance) (get amount proposal))
      )
    false
  )
)

;; Returns how many more approvals a proposal still needs, or 0 if ready.
(define-read-only (get-approvals-needed (proposal-id uint))
  (match (map-get? proposals { id: proposal-id })
    proposal
      (let (
          (count  (get approval-count proposal))
          (thresh (var-get approval-threshold))
        )
        (if (>= count thresh)
          u0
          (- thresh count)
        )
      )
    u0
  )
)

;; Convenience: check all roles for a given address in one call.
(define-read-only (check-member (addr principal))
  {
    is-executor:    (is-executor addr),
    is-beneficiary: (is-beneficiary addr),
    is-grantor:     (is-grantor addr)
  }
)
