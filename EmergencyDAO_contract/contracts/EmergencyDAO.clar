;; title: EmergencyDAO
;; version: 1.0.0
;; summary: Emergency response coordination DAO with time-weighted voting and expedited execution
;; description:
;;   A governance contract designed for crisis decision-making. Members submit proposals
;;   with one of four urgency levels (LOW / MEDIUM / HIGH / CRITICAL). Each urgency level
;;   maps to a shorter voting window and a lower quorum requirement so that critical
;;   decisions can be reached and executed quickly. Votes are time-weighted: the earlier
;;   a member votes within the window the higher the weight their vote carries, incentivising
;;   rapid participation during emergencies.

;; ============================================================
;; Error Codes
;; ============================================================

(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-NOT-MEMBER            (err u101))
(define-constant ERR-ALREADY-MEMBER        (err u102))
(define-constant ERR-PROPOSAL-NOT-FOUND    (err u103))
(define-constant ERR-PROPOSAL-EXPIRED      (err u104))
(define-constant ERR-PROPOSAL-ACTIVE       (err u105))
(define-constant ERR-ALREADY-VOTED         (err u106))
(define-constant ERR-PROPOSAL-NOT-PASSED   (err u107))
(define-constant ERR-INVALID-URGENCY       (err u109))
(define-constant ERR-INVALID-TITLE         (err u110))
(define-constant ERR-NO-QUORUM             (err u111))

;; ============================================================
;; Urgency Levels
;; ============================================================

(define-constant URGENCY-LOW      u0)
(define-constant URGENCY-MEDIUM   u1)
(define-constant URGENCY-HIGH     u2)
(define-constant URGENCY-CRITICAL u3)

;; ============================================================
;; Voting Periods (blocks)
;; Stacks produces ~1 block per 10 seconds on average (~144/day).
;; ============================================================

(define-constant VOTING-PERIOD-LOW      u144)  ;; ~1 day
(define-constant VOTING-PERIOD-MEDIUM   u72)   ;; ~12 hours
(define-constant VOTING-PERIOD-HIGH     u36)   ;; ~6 hours
(define-constant VOTING-PERIOD-CRITICAL u12)   ;; ~2 hours

;; ============================================================
;; Vote Weight Bounds (basis points, 10 000 = 100 %)
;; A vote cast at the very first block earns MAX-VOTE-WEIGHT.
;; A vote cast at the very last block earns MIN-VOTE-WEIGHT.
;; ============================================================

(define-constant MAX-VOTE-WEIGHT u10000)
(define-constant MIN-VOTE-WEIGHT u1000)

;; ============================================================
;; Quorum Requirements (basis points of total active members)
;; ============================================================

(define-constant QUORUM-LOW      u5000)   ;; 50 %
(define-constant QUORUM-MEDIUM   u4000)   ;; 40 %
(define-constant QUORUM-HIGH     u3000)   ;; 30 %
(define-constant QUORUM-CRITICAL u2500)   ;; 25 %

;; ============================================================
;; Proposal Status Codes
;; ============================================================

(define-constant STATUS-ACTIVE    u0)
(define-constant STATUS-PASSED    u1)
(define-constant STATUS-FAILED    u2)
(define-constant STATUS-EXECUTED  u3)
(define-constant STATUS-CANCELLED u4)

;; ============================================================
;; Contract Owner (captured at deploy time)
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; ============================================================
;; Data Variables
;; ============================================================

(define-data-var proposal-count uint u0)
(define-data-var member-count   uint u0)

;; ============================================================
;; Data Maps
;; ============================================================

(define-map members principal
  {
    is-active:          bool,
    joined-at:          uint,
    proposals-created:  uint,
    votes-cast:         uint
  }
)

(define-map proposals uint
  {
    proposer:          principal,
    title:             (string-ascii 100),
    description:       (string-ascii 500),
    urgency-level:     uint,
    start-block:       uint,
    end-block:         uint,
    status:            uint,
    total-yes-weight:  uint,
    total-no-weight:   uint,
    yes-votes:         uint,
    no-votes:          uint,
    executed-at:       (optional uint)
  }
)

(define-map votes { proposal-id: uint, voter: principal }
  {
    weight:    uint,
    vote-for:  bool,
    voted-at:  uint
  }
)

;; ============================================================
;; Private Helpers
;; ============================================================

;; Return the voting period (in blocks) for a given urgency level.
(define-private (get-voting-period (urgency uint))
  (if (is-eq urgency URGENCY-CRITICAL)
    VOTING-PERIOD-CRITICAL
    (if (is-eq urgency URGENCY-HIGH)
      VOTING-PERIOD-HIGH
      (if (is-eq urgency URGENCY-MEDIUM)
        VOTING-PERIOD-MEDIUM
        VOTING-PERIOD-LOW
      )
    )
  )
)

;; Return the quorum threshold (bps) for a given urgency level.
(define-private (get-quorum-bps (urgency uint))
  (if (is-eq urgency URGENCY-CRITICAL)
    QUORUM-CRITICAL
    (if (is-eq urgency URGENCY-HIGH)
      QUORUM-HIGH
      (if (is-eq urgency URGENCY-MEDIUM)
        QUORUM-MEDIUM
        QUORUM-LOW
      )
    )
  )
)

;; Validate that the supplied urgency value is one of the four defined levels.
(define-private (is-valid-urgency (urgency uint))
  (or (is-eq urgency URGENCY-LOW)
      (or (is-eq urgency URGENCY-MEDIUM)
          (or (is-eq urgency URGENCY-HIGH)
              (is-eq urgency URGENCY-CRITICAL)
          )
      )
  )
)

;; Calculate time-weighted vote weight.
;; Weight decreases linearly from MAX-VOTE-WEIGHT (at the opening block)
;; to MIN-VOTE-WEIGHT (at the closing block).
;;
;; weight = MAX - ( elapsed * (MAX - MIN) / period )
(define-private (calculate-vote-weight (start-block uint) (end-block uint) (current-block uint))
  (let (
    (period          (- end-block start-block))
    (elapsed         (if (>= current-block start-block)
                       (- current-block start-block)
                       u0))
    (capped-elapsed  (if (> elapsed period) period elapsed))
    (weight-range    (- MAX-VOTE-WEIGHT MIN-VOTE-WEIGHT))
    (reduction       (/ (* capped-elapsed weight-range) period))
  )
    (- MAX-VOTE-WEIGHT reduction)
  )
)

;; Check whether the voter-participation quorum has been reached.
;; Avoids a second map lookup by accepting the proposal tuple directly.
(define-private (quorum-reached (yes-v uint) (no-v uint) (urgency uint))
  (let (
    (total-voters  (+ yes-v no-v))
    (total-members (var-get member-count))
    (quorum-bps    (get-quorum-bps urgency))
  )
    (if (is-eq total-members u0)
      false
      ;; total-voters / total-members >= quorum-bps / 10000
      ;; rearranged to avoid division: total-voters * 10000 >= total-members * quorum-bps
      (>= (* total-voters u10000) (* total-members quorum-bps))
    )
  )
)

;; ============================================================
;; Public Functions
;; ============================================================

;; ------------------------------------------------------------------
;; Membership Management (owner only)
;; ------------------------------------------------------------------

;; Enrol a new voting member.
(define-public (add-member (new-member principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? members new-member)) ERR-ALREADY-MEMBER)
    (map-set members new-member {
      is-active:         true,
      joined-at:         stacks-block-height,
      proposals-created: u0,
      votes-cast:        u0
    })
    (var-set member-count (+ (var-get member-count) u1))
    (ok true)
  )
)

;; Deactivate an existing member. Their historical votes are preserved.
(define-public (remove-member (member principal))
  (let (
    (data (unwrap! (map-get? members member) ERR-NOT-MEMBER))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active data) ERR-NOT-MEMBER)
    (map-set members member (merge data { is-active: false }))
    (var-set member-count (- (var-get member-count) u1))
    (ok true)
  )
)

;; ------------------------------------------------------------------
;; Proposal Lifecycle
;; ------------------------------------------------------------------

;; Submit a new emergency proposal.
;; urgency-level must be one of the four URGENCY-* constants.
(define-public (create-proposal
  (title       (string-ascii 100))
  (description (string-ascii 500))
  (urgency-level uint)
)
  (let (
    (data        (unwrap! (map-get? members tx-sender) ERR-NOT-MEMBER))
    (pid         (+ (var-get proposal-count) u1))
    (period      (get-voting-period urgency-level))
    (start       stacks-block-height)
    (end         (+ stacks-block-height period))
  )
    (asserts! (get is-active data) ERR-NOT-MEMBER)
    (asserts! (is-valid-urgency urgency-level) ERR-INVALID-URGENCY)
    (asserts! (> (len title) u0) ERR-INVALID-TITLE)
    (map-set proposals pid {
      proposer:         tx-sender,
      title:            title,
      description:      description,
      urgency-level:    urgency-level,
      start-block:      start,
      end-block:        end,
      status:           STATUS-ACTIVE,
      total-yes-weight: u0,
      total-no-weight:  u0,
      yes-votes:        u0,
      no-votes:         u0,
      executed-at:      none
    })
    (var-set proposal-count pid)
    (map-set members tx-sender
      (merge data { proposals-created: (+ (get proposals-created data) u1) })
    )
    (ok pid)
  )
)

;; Cast a time-weighted vote on an active proposal.
;; vote-for: true = YES, false = NO.
;; Returns the weight assigned to this vote.
(define-public (vote (proposal-id uint) (vote-for bool))
  (let (
    (member-data (unwrap! (map-get? members tx-sender) ERR-NOT-MEMBER))
    (proposal    (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (vote-key    { proposal-id: proposal-id, voter: tx-sender })
    (cur-block   stacks-block-height)
    (weight      (calculate-vote-weight
                   (get start-block proposal)
                   (get end-block   proposal)
                   cur-block))
  )
    (asserts! (get is-active member-data)                         ERR-NOT-MEMBER)
    (asserts! (is-eq (get status proposal) STATUS-ACTIVE)         ERR-PROPOSAL-NOT-FOUND)
    (asserts! (< cur-block (get end-block proposal))              ERR-PROPOSAL-EXPIRED)
    (asserts! (is-none (map-get? votes vote-key))                 ERR-ALREADY-VOTED)

    (map-set votes vote-key {
      weight:   weight,
      vote-for: vote-for,
      voted-at: cur-block
    })

    (if vote-for
      (map-set proposals proposal-id
        (merge proposal {
          total-yes-weight: (+ (get total-yes-weight proposal) weight),
          yes-votes:        (+ (get yes-votes proposal) u1)
        })
      )
      (map-set proposals proposal-id
        (merge proposal {
          total-no-weight: (+ (get total-no-weight proposal) weight),
          no-votes:        (+ (get no-votes proposal) u1)
        })
      )
    )

    (map-set members tx-sender
      (merge member-data { votes-cast: (+ (get votes-cast member-data) u1) })
    )
    (ok weight)
  )
)

;; Finalise a proposal once its voting window has closed.
;; Transitions it to PASSED (quorum met + yes-weight > no-weight) or FAILED.
;; Anyone may call this after the end-block.
(define-public (finalize-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
  )
    (asserts! (is-eq (get status proposal) STATUS-ACTIVE)   ERR-PROPOSAL-NOT-FOUND)
    (asserts! (>= stacks-block-height (get end-block proposal)) ERR-PROPOSAL-ACTIVE)
    (let (
      (yes-w   (get total-yes-weight proposal))
      (no-w    (get total-no-weight  proposal))
      (yes-v   (get yes-votes proposal))
      (no-v    (get no-votes  proposal))
      (urgency (get urgency-level proposal))
      (passed  (and (quorum-reached yes-v no-v urgency) (> yes-w no-w)))
      (new-status (if passed STATUS-PASSED STATUS-FAILED))
    )
      (map-set proposals proposal-id (merge proposal { status: new-status }))
      (ok passed)
    )
  )
)

;; Execute a PASSED proposal, marking it as EXECUTED.
;; In production the contract body would dispatch the on-chain action;
;; this implementation records execution with a block timestamp.
;; Anyone may trigger execution once a proposal has passed.
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
  )
    (asserts! (is-eq (get status proposal) STATUS-PASSED) ERR-PROPOSAL-NOT-PASSED)
    (map-set proposals proposal-id
      (merge proposal {
        status:      STATUS-EXECUTED,
        executed-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

;; Cancel an ACTIVE proposal.
;; Only the original proposer or the contract owner may cancel.
(define-public (cancel-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
  )
    (asserts! (is-eq (get status proposal) STATUS-ACTIVE) ERR-PROPOSAL-NOT-FOUND)
    (asserts!
      (or (is-eq tx-sender CONTRACT-OWNER)
          (is-eq tx-sender (get proposer proposal)))
      ERR-NOT-AUTHORIZED
    )
    (map-set proposals proposal-id (merge proposal { status: STATUS-CANCELLED }))
    (ok true)
  )
)

;; ============================================================
;; Read-Only Functions
;; ============================================================

;; Return the full proposal record.
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

;; Return a member's vote on a specific proposal.
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Return the full member record.
(define-read-only (get-member (member principal))
  (map-get? members member)
)

;; Convenience: is this principal an active member?
(define-read-only (is-member (addr principal))
  (match (map-get? members addr)
    data (get is-active data)
    false
  )
)

;; Total number of proposals ever created.
(define-read-only (get-proposal-count)
  (var-get proposal-count)
)

;; Total number of currently active members.
(define-read-only (get-member-count)
  (var-get member-count)
)

;; Preview the vote weight a member would receive if they voted right now.
(define-read-only (get-current-vote-weight (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal
    (some (calculate-vote-weight
            (get start-block proposal)
            (get end-block   proposal)
            stacks-block-height))
    none
  )
)

;; Summary of a proposal's voting results.
(define-read-only (get-proposal-result (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal
    (some {
      yes-weight:  (get total-yes-weight proposal),
      no-weight:   (get total-no-weight  proposal),
      yes-votes:   (get yes-votes proposal),
      no-votes:    (get no-votes  proposal),
      status:      (get status    proposal),
      passed:      (is-eq (get status proposal) STATUS-PASSED)
    })
    none
  )
)

;; Look up the voting period (in blocks) for a given urgency level.
(define-read-only (get-voting-period-for-urgency (urgency uint))
  (get-voting-period urgency)
)

;; Look up the quorum requirement (bps) for a given urgency level.
(define-read-only (get-quorum-for-urgency (urgency uint))
  (get-quorum-bps urgency)
)
