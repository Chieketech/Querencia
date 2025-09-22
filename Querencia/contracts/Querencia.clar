;; ========================================
;; QUERENCIA BOUNTY MANAGEMENT SYSTEM
;; ========================================
;; A comprehensive DeFi bounty platform with reputation weighting,
;; milestone-based payments, and dispute resolution for the Stacks blockchain.

;; ========================================
;; CONSTANTS & ERRORS
;; ========================================

(define-constant CONTRACT_OWNER tx-sender)
(define-constant PLATFORM_FEE u250) ;; 2.5% in basis points
(define-constant MIN_BOUNTY_AMOUNT u100000) ;; 0.1 STX minimum
(define-constant MAX_MILESTONES u5)
(define-constant DISPUTE_WINDOW u144) ;; ~24 hours in blocks
(define-constant ARBITRATION_BOND u50000) ;; 0.05 STX bond

;; Error codes
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_BOUNTY_NOT_FOUND (err u101))
(define-constant ERR_INSUFFICIENT_FUNDS (err u102))
(define-constant ERR_INVALID_STATUS (err u104))
(define-constant ERR_DEADLINE_PASSED (err u105))
(define-constant ERR_INVALID_MILESTONE (err u106))
(define-constant ERR_INSUFFICIENT_REPUTATION (err u108))
(define-constant ERR_INVALID_PARAMETERS (err u109))
(define-constant ERR_CONTRACT_PAUSED (err u111))

;; Status constants
(define-constant STATUS_OPEN u0)
(define-constant STATUS_ASSIGNED u1)
(define-constant STATUS_IN_PROGRESS u2)
(define-constant STATUS_COMPLETED u4)
(define-constant STATUS_CANCELLED u5)
(define-constant STATUS_DISPUTED u6)

;; ========================================
;; DATA STRUCTURES
;; ========================================

;; Core bounty structure
(define-map bounties
  uint
  {
    creator: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    total-amount: uint,
    remaining-amount: uint,
    assignee: (optional principal),
    status: uint,
    deadline: uint,
    created-at: uint,
    required-reputation: uint,
    milestone-count: uint,
    completed-milestones: uint
  }
)

;; Milestone structure
(define-map milestones
  {bounty-id: uint, milestone-index: uint}
  {
    description: (string-ascii 200),
    amount: uint,
    deadline: uint,
    completed: bool,
    approved-by-creator: bool,
    submission-data: (optional (string-ascii 300))
  }
)

;; User reputation
(define-map user-reputation
  principal
  {
    total-score: uint,
    completed-bounties: uint,
    successful-rate: uint,
    last-updated: uint,
    is-arbitrator: bool,
    arbitration-success-rate: uint
  }
)

;; Dispute management
(define-map disputes
  uint
  {
    initiator: principal,
    reason: (string-ascii 300),
    created-at: uint,
    arbitrator: (optional principal),
    resolution: (optional (string-ascii 300)),
    resolved: bool,
    resolution-in-favor-of: (optional principal)
  }
)

;; Bounty applications
(define-map bounty-applications
  {bounty-id: uint, applicant: principal}
  {
    applied-at: uint,
    message: (string-ascii 300),
    reputation-at-application: uint
  }
)

;; Contract state
(define-data-var next-bounty-id uint u1)
(define-data-var total-bounties-created uint u0)
(define-data-var total-value-locked uint u0)
(define-data-var platform-treasury uint u0)
(define-data-var contract-paused bool false)

;; ========================================
;; UTILITY FUNCTIONS
;; ========================================

(define-private (min-uint (a uint) (b uint))
  (if (<= a b) a b)
)

(define-private (max-uint (a uint) (b uint))
  (if (>= a b) a b)
)

(define-private (calculate-fee (amount uint))
  (/ (* amount PLATFORM_FEE) u10000)
)

(define-read-only (get-user-reputation (user principal))
  (default-to 
    {
      total-score: u0, 
      completed-bounties: u0, 
      successful-rate: u10000, 
      last-updated: u0, 
      is-arbitrator: false, 
      arbitration-success-rate: u10000
    }
    (map-get? user-reputation user)
  )
)

(define-private (meets-reputation-requirement (user principal) (required-reputation uint))
  (>= (get total-score (get-user-reputation user)) required-reputation)
)

(define-private (is-paused)
  (var-get contract-paused)
)

;; ========================================
;; CORE BOUNTY FUNCTIONS
;; ========================================

;; Create simple bounty with single milestone
(define-public (create-simple-bounty 
  (title (string-ascii 100))
  (description (string-ascii 500))
  (total-amount uint)
  (deadline uint)
  (required-reputation uint)
)
  (let (
    (bounty-id (var-get next-bounty-id))
    (fee (calculate-fee total-amount))
    (escrow-amount (+ total-amount fee))
  )
    ;; Validations
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (>= total-amount MIN_BOUNTY_AMOUNT) ERR_INVALID_PARAMETERS)
    (asserts! (> deadline stacks-block-height) ERR_INVALID_PARAMETERS)
    
    ;; Transfer funds to contract
    (try! (stx-transfer? escrow-amount tx-sender (as-contract tx-sender)))
    
    ;; Create bounty record
    (map-set bounties bounty-id
      {
        creator: tx-sender,
        title: title,
        description: description,
        total-amount: total-amount,
        remaining-amount: total-amount,
        assignee: none,
        status: STATUS_OPEN,
        deadline: deadline,
        created-at: stacks-block-height,
        required-reputation: required-reputation,
        milestone-count: u1,
        completed-milestones: u0
      }
    )
    
    ;; Create single milestone
    (map-set milestones {bounty-id: bounty-id, milestone-index: u0}
      {
        description: "Complete bounty task",
        amount: total-amount,
        deadline: deadline,
        completed: false,
        approved-by-creator: false,
        submission-data: none
      }
    )
    
    ;; Update contract state
    (var-set next-bounty-id (+ bounty-id u1))
    (var-set total-bounties-created (+ (var-get total-bounties-created) u1))
    (var-set total-value-locked (+ (var-get total-value-locked) total-amount))
    (var-set platform-treasury (+ (var-get platform-treasury) fee))
    
    (ok bounty-id)
  )
)

;; Apply for a bounty
(define-public (apply-for-bounty (bounty-id uint) (application-message (string-ascii 300)))
  (let (
    (bounty (unwrap! (map-get? bounties bounty-id) ERR_BOUNTY_NOT_FOUND))
    (user-rep (get-user-reputation tx-sender))
  )
    ;; Validations
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (is-eq (get status bounty) STATUS_OPEN) ERR_INVALID_STATUS)
    (asserts! (< stacks-block-height (get deadline bounty)) ERR_DEADLINE_PASSED)
    (asserts! (meets-reputation-requirement tx-sender (get required-reputation bounty)) ERR_INSUFFICIENT_REPUTATION)
    (asserts! (is-none (get assignee bounty)) ERR_INVALID_STATUS)
    
    ;; Store application
    (map-set bounty-applications {bounty-id: bounty-id, applicant: tx-sender}
      {
        applied-at: stacks-block-height,
        message: application-message,
        reputation-at-application: (get total-score user-rep)
      }
    )
    
    (ok true)
  )
)

;; Assign bounty to applicant
(define-public (assign-bounty (bounty-id uint) (assignee principal))
  (let ((bounty (unwrap! (map-get? bounties bounty-id) ERR_BOUNTY_NOT_FOUND)))
    ;; Validations
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (is-eq tx-sender (get creator bounty)) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status bounty) STATUS_OPEN) ERR_INVALID_STATUS)
    (asserts! (< stacks-block-height (get deadline bounty)) ERR_DEADLINE_PASSED)
    (asserts! (is-some (map-get? bounty-applications {bounty-id: bounty-id, applicant: assignee})) ERR_NOT_AUTHORIZED)
    
    ;; Assign bounty
    (map-set bounties bounty-id (merge bounty
      {
        assignee: (some assignee),
        status: STATUS_ASSIGNED
      }
    ))
    
    (ok true)
  )
)

;; Start working on bounty
(define-public (start-work (bounty-id uint))
  (let ((bounty (unwrap! (map-get? bounties bounty-id) ERR_BOUNTY_NOT_FOUND)))
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (is-eq (some tx-sender) (get assignee bounty)) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status bounty) STATUS_ASSIGNED) ERR_INVALID_STATUS)
    
    (map-set bounties bounty-id (merge bounty {status: STATUS_IN_PROGRESS}))
    (ok true)
  )
)

;; Submit milestone completion
(define-public (submit-milestone 
  (bounty-id uint) 
  (milestone-index uint) 
  (submission-data (string-ascii 300))
)
  (let (
    (bounty (unwrap! (map-get? bounties bounty-id) ERR_BOUNTY_NOT_FOUND))
    (milestone (unwrap! (map-get? milestones {bounty-id: bounty-id, milestone-index: milestone-index}) ERR_INVALID_MILESTONE))
  )
    ;; Validations
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (is-eq (some tx-sender) (get assignee bounty)) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status bounty) STATUS_IN_PROGRESS) ERR_INVALID_STATUS)
    (asserts! (not (get completed milestone)) ERR_INVALID_STATUS)
    (asserts! (< milestone-index (get milestone-count bounty)) ERR_INVALID_MILESTONE)
    
    ;; Update milestone
    (map-set milestones {bounty-id: bounty-id, milestone-index: milestone-index}
      (merge milestone
        {
          completed: true,
          submission-data: (some submission-data)
        }
      )
    )
    
    (ok true)
  )
)

;; Approve milestone and release payment
(define-public (approve-milestone (bounty-id uint) (milestone-index uint))
  (let (
    (bounty (unwrap! (map-get? bounties bounty-id) ERR_BOUNTY_NOT_FOUND))
    (milestone (unwrap! (map-get? milestones {bounty-id: bounty-id, milestone-index: milestone-index}) ERR_INVALID_MILESTONE))
    (assignee (unwrap! (get assignee bounty) ERR_BOUNTY_NOT_FOUND))
    (milestone-amount (get amount milestone))
  )
    ;; Validations
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (is-eq tx-sender (get creator bounty)) ERR_NOT_AUTHORIZED)
    (asserts! (get completed milestone) ERR_INVALID_STATUS)
    (asserts! (not (get approved-by-creator milestone)) ERR_INVALID_STATUS)
    (asserts! (< milestone-index (get milestone-count bounty)) ERR_INVALID_MILESTONE)
    
    ;; Process payment
    (try! (as-contract (stx-transfer? milestone-amount tx-sender assignee)))
    
    ;; Update milestone
    (map-set milestones {bounty-id: bounty-id, milestone-index: milestone-index}
      (merge milestone {approved-by-creator: true})
    )
    
    ;; Update bounty
    (let ((new-completed-milestones (+ (get completed-milestones bounty) u1)))
      (map-set bounties bounty-id (merge bounty
        {
          remaining-amount: (- (get remaining-amount bounty) milestone-amount),
          completed-milestones: new-completed-milestones,
          status: (if (is-eq new-completed-milestones (get milestone-count bounty)) 
                    STATUS_COMPLETED 
                    STATUS_IN_PROGRESS)
        }
      ))
      
      ;; Update reputation if bounty completed
      (if (is-eq new-completed-milestones (get milestone-count bounty))
        (begin
          (update-user-reputation assignee true)
          (ok true)
        )
        (ok true)
      )
    )
  )
)

;; Cancel bounty
(define-public (cancel-bounty (bounty-id uint))
  (let ((bounty (unwrap! (map-get? bounties bounty-id) ERR_BOUNTY_NOT_FOUND)))
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (is-eq tx-sender (get creator bounty)) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status bounty) STATUS_OPEN) ERR_INVALID_STATUS)
    
    ;; Refund creator
    (try! (as-contract (stx-transfer? (get total-amount bounty) tx-sender (get creator bounty))))
    
    ;; Update bounty status
    (map-set bounties bounty-id (merge bounty {status: STATUS_CANCELLED}))
    
    ;; Update contract state
    (var-set total-value-locked (- (var-get total-value-locked) (get total-amount bounty)))
    
    (ok true)
  )
)

;; ========================================
;; REPUTATION MANAGEMENT
;; ========================================

(define-private (update-user-reputation (user principal) (successful bool))
  (let (
    (current-rep (get-user-reputation user))
    (reputation-boost (if successful u100 u0))
    (new-completed (+ (get completed-bounties current-rep) u1))
    (new-total-score (+ (get total-score current-rep) reputation-boost))
    (current-successful-count (/ (* (get successful-rate current-rep) (get completed-bounties current-rep)) u10000))
    (new-successful-count (if successful (+ current-successful-count u1) current-successful-count))
    (new-success-rate (if (> new-completed u0) (/ (* new-successful-count u10000) new-completed) u10000))
  )
    (map-set user-reputation user (merge current-rep
      {
        total-score: new-total-score,
        completed-bounties: new-completed,
        successful-rate: new-success-rate,
        last-updated: stacks-block-height
      }
    ))
  )
)

(define-public (admin-update-reputation (user principal) (score-adjustment uint) (is-positive bool))
  (let ((current-rep (get-user-reputation user)))
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    
    (map-set user-reputation user (merge current-rep
      {
        total-score: (if is-positive 
          (+ (get total-score current-rep) score-adjustment)
          (if (> (get total-score current-rep) score-adjustment)
            (- (get total-score current-rep) score-adjustment)
            u0)),
        last-updated: stacks-block-height
      }
    ))
    (ok true)
  )
)

;; ========================================
;; DISPUTE RESOLUTION
;; ========================================

(define-public (create-dispute (bounty-id uint) (reason (string-ascii 300)))
  (let ((bounty (unwrap! (map-get? bounties bounty-id) ERR_BOUNTY_NOT_FOUND)))
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (or (is-eq tx-sender (get creator bounty)) 
                  (is-eq (some tx-sender) (get assignee bounty))) ERR_NOT_AUTHORIZED)
    (asserts! (is-none (map-get? disputes bounty-id)) ERR_INVALID_STATUS)
    
    ;; Create dispute
    (map-set disputes bounty-id
      {
        initiator: tx-sender,
        reason: reason,
        created-at: stacks-block-height,
        arbitrator: none,
        resolution: none,
        resolved: false,
        resolution-in-favor-of: none
      }
    )
    
    ;; Update bounty status
    (map-set bounties bounty-id (merge bounty {status: STATUS_DISPUTED}))
    
    (ok true)
  )
)

(define-public (assign-arbitrator (bounty-id uint))
  (let (
    (dispute (unwrap! (map-get? disputes bounty-id) ERR_BOUNTY_NOT_FOUND))
    (user-rep (get-user-reputation tx-sender))
  )
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (get is-arbitrator user-rep) ERR_NOT_AUTHORIZED)
    (asserts! (>= (get total-score user-rep) u1000) ERR_INSUFFICIENT_REPUTATION)
    (asserts! (is-none (get arbitrator dispute)) ERR_INVALID_STATUS)
    
    ;; Require arbitration bond
    (try! (stx-transfer? ARBITRATION_BOND tx-sender (as-contract tx-sender)))
    
    ;; Assign arbitrator
    (map-set disputes bounty-id (merge dispute {arbitrator: (some tx-sender)}))
    
    (ok true)
  )
)

(define-public (resolve-dispute 
  (bounty-id uint) 
  (resolution (string-ascii 300)) 
  (in-favor-of principal)
)
  (let (
    (dispute (unwrap! (map-get? disputes bounty-id) ERR_BOUNTY_NOT_FOUND))
    (bounty (unwrap! (map-get? bounties bounty-id) ERR_BOUNTY_NOT_FOUND))
  )
    (asserts! (not (is-paused)) ERR_CONTRACT_PAUSED)
    (asserts! (is-eq (some tx-sender) (get arbitrator dispute)) ERR_NOT_AUTHORIZED)
    (asserts! (not (get resolved dispute)) ERR_INVALID_STATUS)
    
    ;; Process resolution
    (if (is-eq in-favor-of (get creator bounty))
      ;; Refund to creator
      (try! (as-contract (stx-transfer? (get remaining-amount bounty) tx-sender (get creator bounty))))
      ;; Pay to assignee
      (try! (as-contract (stx-transfer? (get remaining-amount bounty) tx-sender 
                                       (unwrap! (get assignee bounty) ERR_BOUNTY_NOT_FOUND))))
    )
    
    ;; Return arbitration bond
    (try! (as-contract (stx-transfer? ARBITRATION_BOND tx-sender tx-sender)))
    
    ;; Update dispute
    (map-set disputes bounty-id (merge dispute
      {
        resolution: (some resolution),
        resolved: true,
        resolution-in-favor-of: (some in-favor-of)
      }
    ))
    
    ;; Update bounty status
    (map-set bounties bounty-id (merge bounty {status: STATUS_COMPLETED}))
    
    ;; Update arbitrator reputation
    (update-arbitrator-reputation tx-sender true)
    
    (ok true)
  )
)

(define-private (update-arbitrator-reputation (arbitrator principal) (successful bool))
  (let ((current-rep (get-user-reputation arbitrator)))
    (map-set user-reputation arbitrator (merge current-rep
      {
        arbitration-success-rate: (if successful 
          (min-uint u10000 (+ (get arbitration-success-rate current-rep) u100))
          (max-uint u0 (- (get arbitration-success-rate current-rep) u200))
        )
      }
    ))
  )
)

;; ========================================
;; ADMIN FUNCTIONS
;; ========================================

(define-public (withdraw-platform-fees)
  (let ((treasury-amount (var-get platform-treasury)))
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (try! (as-contract (stx-transfer? treasury-amount tx-sender CONTRACT_OWNER)))
    (var-set platform-treasury u0)
    (ok treasury-amount)
  )
)

(define-public (add-arbitrator (arbitrator principal))
  (let ((current-rep (get-user-reputation arbitrator)))
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    
    (map-set user-reputation arbitrator (merge current-rep
      {
        is-arbitrator: true,
        arbitration-success-rate: u10000
      }
    ))
    
    (ok true)
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; ========================================
;; READ-ONLY FUNCTIONS
;; ========================================

(define-read-only (get-bounty (bounty-id uint))
  (map-get? bounties bounty-id)
)

(define-read-only (get-milestone (bounty-id uint) (milestone-index uint))
  (map-get? milestones {bounty-id: bounty-id, milestone-index: milestone-index})
)

(define-read-only (get-dispute (bounty-id uint))
  (map-get? disputes bounty-id)
)

(define-read-only (get-bounty-application (bounty-id uint) (applicant principal))
  (map-get? bounty-applications {bounty-id: bounty-id, applicant: applicant})
)

(define-read-only (get-contract-stats)
  {
    total-bounties: (var-get total-bounties-created),
    total-value-locked: (var-get total-value-locked),
    platform-treasury: (var-get platform-treasury),
    next-bounty-id: (var-get next-bounty-id),
    is-paused: (var-get contract-paused)
  }
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

(define-read-only (get-user-profile (user principal))
  (let (
    (rep (get-user-reputation user))
    (score (get total-score rep))
  )
    {
      reputation: rep,
      can-arbitrate: (and (get is-arbitrator rep) (>= score u1000)),
      performance-tier: (if (>= score u5000)
        "Expert"
        (if (>= score u2000)
          "Advanced"
          (if (>= score u500)
            "Intermediate"
            "Beginner"
          )
        )
      )
    }
  )
)

(define-read-only (validate-bounty-params (total-amount uint) (deadline uint))
  {
    valid-amount: (>= total-amount MIN_BOUNTY_AMOUNT),
    valid-deadline: (> deadline stacks-block-height),
    estimated-fee: (calculate-fee total-amount),
    min-bounty-amount: MIN_BOUNTY_AMOUNT
  }
)

(define-read-only (get-platform-metrics)
  (let (
    (total-bounties (var-get total-bounties-created))
    (treasury (var-get platform-treasury))
    (tvl (var-get total-value-locked))
  )
    {
      total-bounties-created: total-bounties,
      total-value-locked: tvl,
      platform-treasury: treasury,
      average-bounty-size: (if (> total-bounties u0) (/ tvl total-bounties) u0),
      platform-fee-rate: PLATFORM_FEE
    }
  )
)

;; Initialize contract owner as arbitrator
(map-set user-reputation CONTRACT_OWNER
  {
    total-score: u10000,
    completed-bounties: u0,
    successful-rate: u10000,
    last-updated: stacks-block-height,
    is-arbitrator: true,
    arbitration-success-rate: u10000
  }
)