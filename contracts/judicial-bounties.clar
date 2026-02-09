;; title: judicial-bounties
;; version: 1.0.0
;; summary: On-Chain Judicial Bounties - Reward verified case resolutions
;; description: A decentralized platform for creating, funding, and resolving judicial cases with community-driven bounties

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u401))
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-INVALID-AMOUNT (err u400))
(define-constant ERR-CASE-NOT-ACTIVE (err u402))
(define-constant ERR-ALREADY-CLAIMED (err u403))
(define-constant ERR-INSUFFICIENT-FUNDS (err u405))
(define-constant ERR-VOTING-CLOSED (err u406))
(define-constant ERR-ALREADY-VOTED (err u407))
(define-constant ERR-INVALID-STATUS (err u408))

;; case status constants
(define-constant STATUS-OPEN u1)
(define-constant STATUS-CLAIMED u2)
(define-constant STATUS-RESOLVED u3)
(define-constant STATUS-DISPUTED u4)
(define-constant STATUS-CLOSED u5)

;; minimum amounts and timeouts
(define-constant MIN-BOUNTY-AMOUNT u1000000) ;; 1 STX in microSTX
(define-constant VOTING-PERIOD u1440) ;; 1440 blocks (~10 days)
(define-constant PLATFORM-FEE-PERCENT u5) ;; 5% platform fee

;; data vars
(define-data-var next-case-id uint u1)
(define-data-var total-cases uint u0)
(define-data-var total-bounty-pool uint u0)
(define-data-var contract-paused bool false)

;; data maps
;; Case data structure
(define-map cases uint {
  creator: principal,
  title: (string-ascii 128),
  description: (string-ascii 512),
  evidence-hash: (string-ascii 64),
  bounty-amount: uint,
  status: uint,
  arbitrator: (optional principal),
  created-at: uint,
  claimed-at: (optional uint),
  resolved-at: (optional uint),
  resolution-hash: (optional (string-ascii 64)),
  votes-for: uint,
  votes-against: uint,
  voting-deadline: (optional uint)
})

;; Arbitrator profiles
(define-map arbitrators principal {
  reputation-score: uint,
  cases-resolved: uint,
  total-earned: uint,
  is-active: bool,
  joined-at: uint
})

;; Bounty contributions tracking
(define-map case-contributors {case-id: uint, contributor: principal} uint)

;; Voting records
(define-map case-votes {case-id: uint, voter: principal} bool)

;; Resolution proposals
(define-map case-resolutions uint {
  arbitrator: principal,
  resolution-text: (string-ascii 512),
  evidence-hash: (string-ascii 64),
  submitted-at: uint,
  approved: bool
})

;; public functions
;; Create a new judicial case
(define-public (create-case (title (string-ascii 128)) 
                           (description (string-ascii 512)) 
                           (evidence-hash (string-ascii 64))
                           (initial-bounty uint))
  (let (
    (case-id (var-get next-case-id))
  )
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (>= initial-bounty MIN-BOUNTY-AMOUNT) ERR-INVALID-AMOUNT)
    (asserts! (> (len title) u0) ERR-INVALID-AMOUNT)
    
    (try! (stx-transfer? initial-bounty tx-sender (as-contract tx-sender)))
    
    (map-set cases case-id {
      creator: tx-sender,
      title: title,
      description: description,
      evidence-hash: evidence-hash,
      bounty-amount: initial-bounty,
      status: STATUS-OPEN,
      arbitrator: none,
      created-at: stacks-block-height,
      claimed-at: none,
      resolved-at: none,
      resolution-hash: none,
      votes-for: u0,
      votes-against: u0,
      voting-deadline: none
    })
    
    (map-set case-contributors {case-id: case-id, contributor: tx-sender} initial-bounty)
    
    (var-set next-case-id (+ case-id u1))
    (var-set total-cases (+ (var-get total-cases) u1))
    (var-set total-bounty-pool (+ (var-get total-bounty-pool) initial-bounty))
    
    (ok case-id)
  )
)

;; Fund an existing case bounty
(define-public (fund-bounty (case-id uint) (amount uint))
  (let (
    (case-data (unwrap! (map-get? cases case-id) ERR-NOT-FOUND))
    (current-contribution (default-to u0 (map-get? case-contributors {case-id: case-id, contributor: tx-sender})))
  )
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (>= amount u100000) ERR-INVALID-AMOUNT) ;; Min 0.1 STX contribution
    (asserts! (is-eq (get status case-data) STATUS-OPEN) ERR-CASE-NOT-ACTIVE)
    
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    (map-set cases case-id 
      (merge case-data {bounty-amount: (+ (get bounty-amount case-data) amount)}))
    
    (map-set case-contributors 
      {case-id: case-id, contributor: tx-sender} 
      (+ current-contribution amount))
    
    (var-set total-bounty-pool (+ (var-get total-bounty-pool) amount))
    
    (ok true)
  )
)

;; Register as an arbitrator
(define-public (register-arbitrator)
  (begin
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? arbitrators tx-sender)) ERR-ALREADY-CLAIMED)
    
    (map-set arbitrators tx-sender {
      reputation-score: u100, ;; Starting reputation
      cases-resolved: u0,
      total-earned: u0,
      is-active: true,
      joined-at: stacks-block-height
    })
    
    (ok true)
  )
)

;; Claim a case for resolution
(define-public (claim-case (case-id uint))
  (let (
    (case-data (unwrap! (map-get? cases case-id) ERR-NOT-FOUND))
    (arbitrator-data (unwrap! (map-get? arbitrators tx-sender) ERR-UNAUTHORIZED))
  )
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status case-data) STATUS-OPEN) ERR-CASE-NOT-ACTIVE)
    (asserts! (get is-active arbitrator-data) ERR-UNAUTHORIZED)
    (asserts! (>= (get reputation-score arbitrator-data) u50) ERR-UNAUTHORIZED)
    
    (map-set cases case-id 
      (merge case-data {
        status: STATUS-CLAIMED,
        arbitrator: (some tx-sender),
        claimed-at: (some stacks-block-height)
      }))
    
    (ok true)
  )
)

;; Submit a resolution for a claimed case
(define-public (submit-resolution (case-id uint) 
                                 (resolution-text (string-ascii 512))
                                 (evidence-hash (string-ascii 64)))
  (let (
    (case-data (unwrap! (map-get? cases case-id) ERR-NOT-FOUND))
  )
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status case-data) STATUS-CLAIMED) ERR-INVALID-STATUS)
    (asserts! (is-eq (some tx-sender) (get arbitrator case-data)) ERR-UNAUTHORIZED)
    (asserts! (> (len resolution-text) u0) ERR-INVALID-AMOUNT)
    
    (map-set case-resolutions case-id {
      arbitrator: tx-sender,
      resolution-text: resolution-text,
      evidence-hash: evidence-hash,
      submitted-at: stacks-block-height,
      approved: false
    })
    
    (map-set cases case-id 
      (merge case-data {
        status: STATUS-RESOLVED,
        resolved-at: (some stacks-block-height),
        resolution-hash: (some evidence-hash),
        voting-deadline: (some (+ stacks-block-height VOTING-PERIOD))
      }))
    
    (ok true)
  )
)

;; Vote on a case resolution
(define-public (vote-on-resolution (case-id uint) (approve bool))
  (let (
    (case-data (unwrap! (map-get? cases case-id) ERR-NOT-FOUND))
    (voting-deadline (unwrap! (get voting-deadline case-data) ERR-VOTING-CLOSED))
  )
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status case-data) STATUS-RESOLVED) ERR-INVALID-STATUS)
    (asserts! (<= stacks-block-height voting-deadline) ERR-VOTING-CLOSED)
    (asserts! (is-none (map-get? case-votes {case-id: case-id, voter: tx-sender})) ERR-ALREADY-VOTED)
    
    (map-set case-votes {case-id: case-id, voter: tx-sender} approve)
    
    (if approve
      (map-set cases case-id 
        (merge case-data {votes-for: (+ (get votes-for case-data) u1)}))
      (map-set cases case-id 
        (merge case-data {votes-against: (+ (get votes-against case-data) u1)}))
    )
    
    (ok true)
  )
)

;; Finalize case and distribute rewards
(define-public (finalize-case (case-id uint))
  (let (
    (case-data (unwrap! (map-get? cases case-id) ERR-NOT-FOUND))
    (voting-deadline (unwrap! (get voting-deadline case-data) ERR-VOTING-CLOSED))
    (arbitrator (unwrap! (get arbitrator case-data) ERR-NOT-FOUND))
    (bounty-amount (get bounty-amount case-data))
    (platform-fee (/ (* bounty-amount PLATFORM-FEE-PERCENT) u100))
    (arbitrator-reward (- bounty-amount platform-fee))
    (votes-for (get votes-for case-data))
    (votes-against (get votes-against case-data))
    (resolution-approved (> votes-for votes-against))
  )
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status case-data) STATUS-RESOLVED) ERR-INVALID-STATUS)
    (asserts! (> stacks-block-height voting-deadline) ERR-VOTING-CLOSED)
    
    (if resolution-approved
      (begin
        ;; Pay arbitrator
        (try! (as-contract (stx-transfer? arbitrator-reward tx-sender arbitrator)))
        
        ;; Update arbitrator stats
        (match (map-get? arbitrators arbitrator)
          arbitrator-data
          (map-set arbitrators arbitrator 
            (merge arbitrator-data {
              cases-resolved: (+ (get cases-resolved arbitrator-data) u1),
              total-earned: (+ (get total-earned arbitrator-data) arbitrator-reward),
              reputation-score: (+ (get reputation-score arbitrator-data) u10)
            }))
          false
        )
        
        (map-set cases case-id (merge case-data {status: STATUS-CLOSED}))
      )
      ;; Resolution rejected - mark as disputed
      (map-set cases case-id (merge case-data {status: STATUS-DISPUTED}))
    )
    
    (var-set total-bounty-pool (- (var-get total-bounty-pool) bounty-amount))
    
    (ok resolution-approved)
  )
)

;; Emergency pause/unpause contract
(define-public (toggle-contract-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set contract-paused (not (var-get contract-paused)))
    (ok (var-get contract-paused))
  )
)

;; read only functions
;; Get case details
(define-read-only (get-case (case-id uint))
  (map-get? cases case-id)
)

;; Get arbitrator profile
(define-read-only (get-arbitrator (arbitrator principal))
  (map-get? arbitrators arbitrator)
)

;; Get case contribution by user
(define-read-only (get-contribution (case-id uint) (contributor principal))
  (default-to u0 (map-get? case-contributors {case-id: case-id, contributor: contributor}))
)

;; Get user's vote on a case
(define-read-only (get-vote (case-id uint) (voter principal))
  (map-get? case-votes {case-id: case-id, voter: voter})
)

;; Get case resolution details
(define-read-only (get-resolution (case-id uint))
  (map-get? case-resolutions case-id)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-cases: (var-get total-cases),
    total-bounty-pool: (var-get total-bounty-pool),
    next-case-id: (var-get next-case-id),
    contract-paused: (var-get contract-paused)
  }
)

;; Get cases by status
(define-read-only (get-cases-by-status (status uint))
  (ok status) ;; Simplified - in production would need indexing
)

;; Check if user can vote on case
(define-read-only (can-vote (case-id uint) (voter principal))
  (match (map-get? cases case-id)
    case-data
    (and 
      (is-eq (get status case-data) STATUS-RESOLVED)
      (match (get voting-deadline case-data)
        deadline (<= stacks-block-height deadline)
        false
      )
      (is-none (map-get? case-votes {case-id: case-id, voter: voter}))
    )
    false
  )
)

;; private functions
;; Calculate reputation score (internal function)
(define-private (calculate-reputation (base-score uint) (cases-resolved uint))
  (+ base-score (* cases-resolved u5))
)
