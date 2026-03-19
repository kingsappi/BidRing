;; BidRing - Procurement Workflow Smart Contract
;; Governs supplier evaluation, bid comparison, and contract-award ratification on-chain
;; Written in Clarity for the Stacks blockchain

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-NOT-FOUND             (err u101))
(define-constant ERR-ALREADY-EXISTS        (err u102))
(define-constant ERR-INVALID-STATUS        (err u103))
(define-constant ERR-INVALID-PARAMS        (err u104))
(define-constant ERR-DEADLINE-PASSED       (err u105))
(define-constant ERR-DEADLINE-NOT-PASSED   (err u106))
(define-constant ERR-ALREADY-VOTED         (err u107))
(define-constant ERR-QUORUM-NOT-MET        (err u108))
(define-constant ERR-BID-CLOSED            (err u109))
(define-constant ERR-SUPPLIER-NOT-APPROVED (err u110))
(define-constant ERR-NO-BIDS               (err u111))
(define-constant ERR-ALREADY-RATIFIED      (err u113))

;; Procurement status codes
(define-constant STATUS-DRAFT       u0)
(define-constant STATUS-OPEN        u1)
(define-constant STATUS-EVALUATING  u2)
(define-constant STATUS-AWARDED     u3)
(define-constant STATUS-CANCELLED   u4)

;; Supplier status codes
(define-constant SUPPLIER-PENDING   u0)
(define-constant SUPPLIER-APPROVED  u1)
(define-constant SUPPLIER-REJECTED  u2)
(define-constant SUPPLIER-SUSPENDED u3)

;; Ratification vote options
(define-constant VOTE-APPROVE u1)
(define-constant VOTE-REJECT  u2)

;; Governance parameters
;; Minimum approve-votes required to ratify an award
(define-constant RATIFICATION-QUORUM u3)
;; Maximum score for each evaluation criterion
(define-constant MAX-SCORE u100)

;; ============================================================
;; DATA VARIABLES
;; ============================================================

(define-data-var procurement-nonce uint u0)
(define-data-var supplier-nonce     uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Administrator registry
(define-map admins principal bool)

;; Evaluator registry - principals allowed to score bids
(define-map evaluators principal bool)

;; Ratifier registry - principals allowed to vote on award ratification
(define-map ratifiers principal bool)

;; Supplier registry
(define-map suppliers
  uint  ;; supplier-id
  {
    address:       principal,
    name:          (string-ascii 80),
    category:      (string-ascii 40),
    status:        uint,
    registered-at: uint,
    updated-at:    uint,
    metadata-url:  (string-ascii 200)
  }
)

;; Reverse lookup: principal -> supplier-id
(define-map supplier-by-address principal uint)

;; Procurement records
(define-map procurements
  uint  ;; procurement-id
  {
    title:          (string-ascii 120),
    description:    (string-ascii 500),
    category:       (string-ascii 40),
    budget:         uint,
    status:         uint,
    created-by:     principal,
    created-at:     uint,
    bid-deadline:   uint,   ;; block height after which bids are closed
    eval-deadline:  uint,   ;; block height after which evaluations close
    awarded-to:     (optional uint),  ;; winning supplier-id (proposed)
    award-ratified: bool,
    metadata-url:   (string-ascii 200)
  }
)

;; Bids submitted by suppliers for a procurement
(define-map bids
  { procurement-id: uint, supplier-id: uint }
  {
    amount:       uint,
    submitted-at: uint,
    proposal-url: (string-ascii 200),
    is-winner:    bool
  }
)

;; Track bidder supplier-ids in insertion order for a procurement
(define-map procurement-bidders
  { procurement-id: uint, index: uint }
  uint  ;; supplier-id
)

;; Count of bids per procurement
(define-map procurement-bid-count uint uint)

;; Evaluation scores - each evaluator scores each bid once
(define-map evaluations
  { procurement-id: uint, supplier-id: uint, evaluator: principal }
  {
    technical-score:  uint,  ;; 0-100
    financial-score:  uint,  ;; 0-100
    compliance-score: uint,  ;; 0-100
    notes:            (string-ascii 300),
    evaluated-at:     uint
  }
)

;; Aggregate evaluation totals per bid (sum of scores across all evaluators)
(define-map evaluation-totals
  { procurement-id: uint, supplier-id: uint }
  {
    total-technical:  uint,
    total-financial:  uint,
    total-compliance: uint,
    evaluator-count:  uint
  }
)

;; Ratification votes for a procurement award
(define-map ratification-votes
  { procurement-id: uint, ratifier: principal }
  uint  ;; VOTE-APPROVE or VOTE-REJECT
)

;; Ratification tallies per procurement
(define-map ratification-tallies
  uint  ;; procurement-id
  {
    approve-count: uint,
    reject-count:  uint,
    total-votes:   uint
  }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-admin (user principal))
  (default-to false (map-get? admins user))
)

(define-private (is-evaluator (user principal))
  (default-to false (map-get? evaluators user))
)

(define-private (is-ratifier (user principal))
  (default-to false (map-get? ratifiers user))
)

(define-private (supplier-id-of (addr principal))
  (map-get? supplier-by-address addr)
)

;; Compute a weighted composite score: technical 40%, financial 40%, compliance 20%
;; Inputs are raw totals (sum across evaluators); returns weighted sum (not yet divided by n)
(define-private (compute-composite-score (tech uint) (fin uint) (comp uint))
  (+ (+ (* tech u40) (* fin u40)) (* comp u20))
)

;; ============================================================
;; ADMIN MANAGEMENT
;; ============================================================

;; Contract owner or existing admin can add a new admin
(define-public (add-admin (new-admin principal))
  (begin
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-admin tx-sender)) ERR-NOT-AUTHORIZED)
    (map-set admins new-admin true)
    (ok true)
  )
)

;; Only contract owner can remove an admin; owner cannot remove themselves
(define-public (remove-admin (target principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq target CONTRACT-OWNER)) ERR-NOT-AUTHORIZED)
    (map-set admins target false)
    (ok true)
  )
)

;; ============================================================
;; EVALUATOR MANAGEMENT
;; ============================================================

(define-public (add-evaluator (evaluator principal))
  (begin
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (map-set evaluators evaluator true)
    (ok true)
  )
)

(define-public (remove-evaluator (evaluator principal))
  (begin
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (map-set evaluators evaluator false)
    (ok true)
  )
)

;; ============================================================
;; RATIFIER MANAGEMENT
;; ============================================================

(define-public (add-ratifier (ratifier principal))
  (begin
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (map-set ratifiers ratifier true)
    (ok true)
  )
)

(define-public (remove-ratifier (ratifier principal))
  (begin
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (map-set ratifiers ratifier false)
    (ok true)
  )
)

;; ============================================================
;; SUPPLIER REGISTRATION
;; ============================================================

;; Any principal can self-register as a supplier - starts in PENDING state
(define-public (register-supplier
    (name         (string-ascii 80))
    (category     (string-ascii 40))
    (metadata-url (string-ascii 200)))
  (let (
    (new-id (+ (var-get supplier-nonce) u1))
  )
    (asserts! (is-none (supplier-id-of tx-sender)) ERR-ALREADY-EXISTS)
    (asserts! (> (len name) u0) ERR-INVALID-PARAMS)
    (map-set suppliers new-id {
      address:       tx-sender,
      name:          name,
      category:      category,
      status:        SUPPLIER-PENDING,
      registered-at: stacks-block-height,
      updated-at:    stacks-block-height,
      metadata-url:  metadata-url
    })
    (map-set supplier-by-address tx-sender new-id)
    (var-set supplier-nonce new-id)
    (ok new-id)
  )
)

;; Admin approves a pending supplier
(define-public (approve-supplier (supplier-id uint))
  (let (
    (supplier (unwrap! (map-get? suppliers supplier-id) ERR-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status supplier) SUPPLIER-PENDING) ERR-INVALID-STATUS)
    (map-set suppliers supplier-id (merge supplier {
      status:     SUPPLIER-APPROVED,
      updated-at: stacks-block-height
    }))
    (ok true)
  )
)

;; Admin rejects a supplier (from any non-approved state)
(define-public (reject-supplier (supplier-id uint))
  (let (
    (supplier (unwrap! (map-get? suppliers supplier-id) ERR-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status supplier) SUPPLIER-APPROVED)) ERR-INVALID-STATUS)
    (map-set suppliers supplier-id (merge supplier {
      status:     SUPPLIER-REJECTED,
      updated-at: stacks-block-height
    }))
    (ok true)
  )
)

;; Admin suspends a previously approved supplier
(define-public (suspend-supplier (supplier-id uint))
  (let (
    (supplier (unwrap! (map-get? suppliers supplier-id) ERR-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status supplier) SUPPLIER-APPROVED) ERR-INVALID-STATUS)
    (map-set suppliers supplier-id (merge supplier {
      status:     SUPPLIER-SUSPENDED,
      updated-at: stacks-block-height
    }))
    (ok true)
  )
)

;; Supplier updates their own metadata URL
(define-public (update-supplier-metadata (metadata-url (string-ascii 200)))
  (let (
    (my-id    (unwrap! (supplier-id-of tx-sender) ERR-NOT-FOUND))
    (supplier (unwrap! (map-get? suppliers my-id) ERR-NOT-FOUND))
  )
    (map-set suppliers my-id (merge supplier {
      metadata-url: metadata-url,
      updated-at:   stacks-block-height
    }))
    (ok true)
  )
)

;; ============================================================
;; PROCUREMENT MANAGEMENT
;; ============================================================

;; Admin creates a new procurement in DRAFT status
(define-public (create-procurement
    (title         (string-ascii 120))
    (description   (string-ascii 500))
    (category      (string-ascii 40))
    (budget        uint)
    (bid-deadline  uint)
    (eval-deadline uint)
    (metadata-url  (string-ascii 200)))
  (let (
    (new-id (+ (var-get procurement-nonce) u1))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> (len title) u0) ERR-INVALID-PARAMS)
    (asserts! (> budget u0) ERR-INVALID-PARAMS)
    (asserts! (> bid-deadline stacks-block-height) ERR-INVALID-PARAMS)
    (asserts! (> eval-deadline bid-deadline) ERR-INVALID-PARAMS)
    (map-set procurements new-id {
      title:          title,
      description:    description,
      category:       category,
      budget:         budget,
      status:         STATUS-DRAFT,
      created-by:     tx-sender,
      created-at:     stacks-block-height,
      bid-deadline:   bid-deadline,
      eval-deadline:  eval-deadline,
      awarded-to:     none,
      award-ratified: false,
      metadata-url:   metadata-url
    })
    (map-set procurement-bid-count new-id u0)
    (map-set ratification-tallies new-id {
      approve-count: u0,
      reject-count:  u0,
      total-votes:   u0
    })
    (var-set procurement-nonce new-id)
    (ok new-id)
  )
)

;; Admin opens a draft procurement for bidding
(define-public (open-procurement (procurement-id uint))
  (let (
    (p (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status p) STATUS-DRAFT) ERR-INVALID-STATUS)
    (asserts! (> (get bid-deadline p) stacks-block-height) ERR-DEADLINE-PASSED)
    (map-set procurements procurement-id (merge p { status: STATUS-OPEN }))
    (ok true)
  )
)

;; Admin cancels a procurement that has not yet been awarded
(define-public (cancel-procurement (procurement-id uint))
  (let (
    (p (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts!
      (or
        (is-eq (get status p) STATUS-DRAFT)
        (or (is-eq (get status p) STATUS-OPEN)
            (is-eq (get status p) STATUS-EVALUATING))
      )
      ERR-INVALID-STATUS
    )
    (map-set procurements procurement-id (merge p { status: STATUS-CANCELLED }))
    (ok true)
  )
)

;; Admin moves procurement from OPEN to EVALUATING after the bid deadline
(define-public (start-evaluation (procurement-id uint))
  (let (
    (p         (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
    (bid-count (default-to u0 (map-get? procurement-bid-count procurement-id)))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status p) STATUS-OPEN) ERR-INVALID-STATUS)
    (asserts! (>= stacks-block-height (get bid-deadline p)) ERR-DEADLINE-NOT-PASSED)
    (asserts! (> bid-count u0) ERR-NO-BIDS)
    (map-set procurements procurement-id (merge p { status: STATUS-EVALUATING }))
    (ok true)
  )
)

;; ============================================================
;; BID SUBMISSION
;; ============================================================

;; An approved supplier submits a bid on an open procurement
(define-public (submit-bid
    (procurement-id uint)
    (amount         uint)
    (proposal-url   (string-ascii 200)))
  (let (
    (my-id    (unwrap! (supplier-id-of tx-sender) ERR-NOT-FOUND))
    (supplier (unwrap! (map-get? suppliers my-id) ERR-NOT-FOUND))
    (p        (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
    (bid-count (default-to u0 (map-get? procurement-bid-count procurement-id)))
  )
    (asserts! (is-eq (get status supplier) SUPPLIER-APPROVED) ERR-SUPPLIER-NOT-APPROVED)
    (asserts! (is-eq (get status p) STATUS-OPEN) ERR-BID-CLOSED)
    (asserts! (< stacks-block-height (get bid-deadline p)) ERR-DEADLINE-PASSED)
    (asserts! (> amount u0) ERR-INVALID-PARAMS)
    ;; Each supplier may submit only one bid per procurement
    (asserts!
      (is-none (map-get? bids { procurement-id: procurement-id, supplier-id: my-id }))
      ERR-ALREADY-EXISTS
    )
    (map-set bids
      { procurement-id: procurement-id, supplier-id: my-id }
      {
        amount:       amount,
        submitted-at: stacks-block-height,
        proposal-url: proposal-url,
        is-winner:    false
      }
    )
    ;; Append supplier-id to the ordered bidder list
    (map-set procurement-bidders
      { procurement-id: procurement-id, index: bid-count }
      my-id
    )
    (map-set procurement-bid-count procurement-id (+ bid-count u1))
    (ok true)
  )
)

;; ============================================================
;; BID EVALUATION
;; ============================================================

;; An authorized evaluator scores a bid during the EVALUATING phase
(define-public (evaluate-bid
    (procurement-id   uint)
    (supplier-id      uint)
    (technical-score  uint)
    (financial-score  uint)
    (compliance-score uint)
    (notes            (string-ascii 300)))
  (let (
    (p      (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
    (existing-totals
      (default-to
        { total-technical: u0, total-financial: u0, total-compliance: u0, evaluator-count: u0 }
        (map-get? evaluation-totals { procurement-id: procurement-id, supplier-id: supplier-id })
      )
    )
  )
    (asserts! (is-evaluator tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status p) STATUS-EVALUATING) ERR-INVALID-STATUS)
    (asserts! (<= stacks-block-height (get eval-deadline p)) ERR-DEADLINE-PASSED)
    (asserts! (<= technical-score MAX-SCORE) ERR-INVALID-PARAMS)
    (asserts! (<= financial-score MAX-SCORE) ERR-INVALID-PARAMS)
    (asserts! (<= compliance-score MAX-SCORE) ERR-INVALID-PARAMS)
    ;; Confirm the bid exists
    (asserts!
      (is-some (map-get? bids { procurement-id: procurement-id, supplier-id: supplier-id }))
      ERR-NOT-FOUND
    )
    ;; Each evaluator may score a given bid only once
    (asserts!
      (is-none (map-get? evaluations
        { procurement-id: procurement-id, supplier-id: supplier-id, evaluator: tx-sender }))
      ERR-ALREADY-VOTED
    )
    ;; Record individual evaluation
    (map-set evaluations
      { procurement-id: procurement-id, supplier-id: supplier-id, evaluator: tx-sender }
      {
        technical-score:  technical-score,
        financial-score:  financial-score,
        compliance-score: compliance-score,
        notes:            notes,
        evaluated-at:     stacks-block-height
      }
    )
    ;; Accumulate totals for average calculation
    (map-set evaluation-totals
      { procurement-id: procurement-id, supplier-id: supplier-id }
      {
        total-technical:  (+ (get total-technical existing-totals)  technical-score),
        total-financial:  (+ (get total-financial existing-totals)  financial-score),
        total-compliance: (+ (get total-compliance existing-totals) compliance-score),
        evaluator-count:  (+ (get evaluator-count existing-totals)  u1)
      }
    )
    (ok true)
  )
)

;; ============================================================
;; AWARD SELECTION
;; ============================================================

;; Admin proposes a winning supplier; the award still requires ratification
(define-public (select-winner
    (procurement-id      uint)
    (winning-supplier-id uint))
  (let (
    (p   (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
    (bid (unwrap!
           (map-get? bids { procurement-id: procurement-id, supplier-id: winning-supplier-id })
           ERR-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status p) STATUS-EVALUATING) ERR-INVALID-STATUS)
    ;; Mark the winning bid flag
    (map-set bids
      { procurement-id: procurement-id, supplier-id: winning-supplier-id }
      (merge bid { is-winner: true })
    )
    ;; Record proposed winner - award-ratified remains false until finalize-ratification
    (map-set procurements procurement-id (merge p {
      awarded-to: (some winning-supplier-id)
    }))
    (ok true)
  )
)

;; ============================================================
;; RATIFICATION
;; ============================================================

;; A ratifier casts an approve or reject vote on the proposed award
(define-public (vote-ratification (procurement-id uint) (vote uint))
  (let (
    (p     (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
    (tally (unwrap! (map-get? ratification-tallies procurement-id) ERR-NOT-FOUND))
  )
    (asserts! (is-ratifier tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status p) STATUS-EVALUATING) ERR-INVALID-STATUS)
    (asserts! (is-some (get awarded-to p)) ERR-NOT-FOUND)
    (asserts! (not (get award-ratified p)) ERR-ALREADY-RATIFIED)
    (asserts! (or (is-eq vote VOTE-APPROVE) (is-eq vote VOTE-REJECT)) ERR-INVALID-PARAMS)
    ;; Each ratifier votes once per procurement
    (asserts!
      (is-none (map-get? ratification-votes
        { procurement-id: procurement-id, ratifier: tx-sender }))
      ERR-ALREADY-VOTED
    )
    (map-set ratification-votes
      { procurement-id: procurement-id, ratifier: tx-sender }
      vote
    )
    (if (is-eq vote VOTE-APPROVE)
      (map-set ratification-tallies procurement-id (merge tally {
        approve-count: (+ (get approve-count tally) u1),
        total-votes:   (+ (get total-votes tally)   u1)
      }))
      (map-set ratification-tallies procurement-id (merge tally {
        reject-count: (+ (get reject-count tally) u1),
        total-votes:  (+ (get total-votes tally)  u1)
      }))
    )
    (ok true)
  )
)

;; Admin finalizes ratification - moves to AWARDED if quorum approvals and majority approve
(define-public (finalize-ratification (procurement-id uint))
  (let (
    (p     (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
    (tally (unwrap! (map-get? ratification-tallies procurement-id) ERR-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status p) STATUS-EVALUATING) ERR-INVALID-STATUS)
    (asserts! (is-some (get awarded-to p)) ERR-NOT-FOUND)
    (asserts! (not (get award-ratified p)) ERR-ALREADY-RATIFIED)
    ;; Must have at least RATIFICATION-QUORUM approve votes
    (asserts! (>= (get approve-count tally) RATIFICATION-QUORUM) ERR-QUORUM-NOT-MET)
    ;; Approvals must outnumber rejections
    (asserts! (> (get approve-count tally) (get reject-count tally)) ERR-QUORUM-NOT-MET)
    (map-set procurements procurement-id (merge p {
      status:         STATUS-AWARDED,
      award-ratified: true
    }))
    (ok true)
  )
)

;; Admin nullifies the proposed award (e.g. ratification failed or re-evaluation needed)
(define-public (reject-award (procurement-id uint))
  (let (
    (p   (unwrap! (map-get? procurements procurement-id) ERR-NOT-FOUND))
    (old-winner (unwrap! (get awarded-to p) ERR-NOT-FOUND))
    (bid (unwrap!
           (map-get? bids { procurement-id: procurement-id, supplier-id: old-winner })
           ERR-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status p) STATUS-EVALUATING) ERR-INVALID-STATUS)
    (asserts! (not (get award-ratified p)) ERR-ALREADY-RATIFIED)
    ;; Unmark the previous winner flag so re-selection is clean
    (map-set bids
      { procurement-id: procurement-id, supplier-id: old-winner }
      (merge bid { is-winner: false })
    )
    ;; Clear the proposed winner; procurement stays in EVALUATING for re-selection
    (map-set procurements procurement-id (merge p {
      awarded-to: none
    }))
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-procurement (procurement-id uint))
  (map-get? procurements procurement-id)
)

(define-read-only (get-supplier (supplier-id uint))
  (map-get? suppliers supplier-id)
)

(define-read-only (get-supplier-by-address (addr principal))
  (match (supplier-id-of addr)
    sid (map-get? suppliers sid)
    none
  )
)

(define-read-only (get-bid (procurement-id uint) (supplier-id uint))
  (map-get? bids { procurement-id: procurement-id, supplier-id: supplier-id })
)

(define-read-only (get-evaluation
    (procurement-id uint)
    (supplier-id    uint)
    (evaluator      principal))
  (map-get? evaluations
    { procurement-id: procurement-id, supplier-id: supplier-id, evaluator: evaluator })
)

(define-read-only (get-evaluation-totals (procurement-id uint) (supplier-id uint))
  (map-get? evaluation-totals { procurement-id: procurement-id, supplier-id: supplier-id })
)

;; Returns the average weighted composite score for a bid (scaled by 100).
;; Weighting: technical 40%, financial 40%, compliance 20%.
;; Returns none when no evaluations exist yet.
(define-read-only (get-average-composite-score (procurement-id uint) (supplier-id uint))
  (match (map-get? evaluation-totals { procurement-id: procurement-id, supplier-id: supplier-id })
    totals
      (let ((n (get evaluator-count totals)))
        (if (> n u0)
          (some
            (/
              (compute-composite-score
                (get total-technical  totals)
                (get total-financial  totals)
                (get total-compliance totals))
              n
            )
          )
          none
        )
      )
    none
  )
)

(define-read-only (get-ratification-tally (procurement-id uint))
  (map-get? ratification-tallies procurement-id)
)

(define-read-only (get-ratification-vote (procurement-id uint) (ratifier principal))
  (map-get? ratification-votes { procurement-id: procurement-id, ratifier: ratifier })
)

(define-read-only (get-procurement-bid-count (procurement-id uint))
  (default-to u0 (map-get? procurement-bid-count procurement-id))
)

(define-read-only (get-bidder-at-index (procurement-id uint) (index uint))
  (map-get? procurement-bidders { procurement-id: procurement-id, index: index })
)

(define-read-only (get-procurement-nonce)
  (var-get procurement-nonce)
)

(define-read-only (get-supplier-nonce)
  (var-get supplier-nonce)
)

(define-read-only (is-admin-check (user principal))
  (is-admin user)
)

(define-read-only (is-evaluator-check (user principal))
  (is-evaluator user)
)

(define-read-only (is-ratifier-check (user principal))
  (is-ratifier user)
)

;; ============================================================
;; INITIALIZATION - bootstrap contract owner as first admin
;; ============================================================

(map-set admins CONTRACT-OWNER true)
