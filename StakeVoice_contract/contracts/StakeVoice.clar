;; title: StakeVoice
;; version: 1.0.0
;; summary: Decentralized registry for investor voting rights, proxy delegation,
;;          and beneficial-owner verification on the Stacks blockchain.
;; description: StakeVoice allows investors to register as beneficial owners of
;;   stake-based voting rights, delegate their votes via proxy, cast votes on
;;   proposals, and verify ownership on-chain. An admin can create proposals and
;;   manage the registry while investors retain sovereign control of their stake.

;; ============================================================================
;; CONSTANTS
;; ============================================================================

;; Contract deployer is the initial admin
(define-constant CONTRACT_OWNER tx-sender)

;; Error codes
(define-constant ERR_UNAUTHORIZED (err u1000))
(define-constant ERR_ALREADY_REGISTERED (err u1001))
(define-constant ERR_NOT_REGISTERED (err u1002))
(define-constant ERR_INVALID_STAKE (err u1003))
(define-constant ERR_SELF_DELEGATION (err u1004))
(define-constant ERR_DELEGATE_NOT_REGISTERED (err u1005))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u1006))
(define-constant ERR_PROPOSAL_NOT_ACTIVE (err u1007))
(define-constant ERR_ALREADY_VOTED (err u1008))
(define-constant ERR_PROPOSAL_EXPIRED (err u1009))
(define-constant ERR_NO_VOTING_POWER (err u1010))
(define-constant ERR_INVALID_TITLE (err u1011))
(define-constant ERR_DELEGATION_EXISTS (err u1012))
(define-constant ERR_NO_DELEGATION (err u1013))
(define-constant ERR_INVALID_PROPOSAL_ID (err u1014))
(define-constant ERR_CIRCULAR_DELEGATION (err u1015))

;; Proposal status constants
(define-constant STATUS_ACTIVE u1)
(define-constant STATUS_CLOSED u2)

;; ============================================================================
;; DATA VARIABLES
;; ============================================================================

;; Admin principal - can create proposals and manage the registry
(define-data-var admin principal CONTRACT_OWNER)

;; Auto-incrementing proposal counter
(define-data-var proposal-counter uint u0)

;; Total registered stake across all investors
(define-data-var total-registered-stake uint u0)

;; ============================================================================
;; DATA MAPS
;; ============================================================================

;; Investor registry: maps an investor to their stake and metadata
(define-map investors
  principal
  {
    stake: uint,
    registered-at: uint,
    active: bool
  }
)

;; Proxy delegation: maps a delegator to their chosen delegate
(define-map delegations
  principal          ;; delegator
  principal          ;; delegate
)

;; Tracks how much extra voting power a delegate has received
(define-map delegated-power
  principal
  uint
)

;; Proposal registry
(define-map proposals
  uint               ;; proposal-id
  {
    title: (string-ascii 80),
    creator: principal,
    status: uint,
    created-at: uint,
    end-height: uint,
    votes-for: uint,
    votes-against: uint,
    total-vote-power: uint
  }
)

;; Tracks whether a given investor has voted on a specific proposal
(define-map votes
  { proposal-id: uint, voter: principal }
  { vote-power: uint, in-favor: bool }
)

;; Beneficial-owner verification status (admin-attested)
(define-map verified-owners
  principal
  {
    verified: bool,
    verified-at: uint
  }
)

;; ============================================================================
;; PRIVATE FUNCTIONS
;; ============================================================================

;; Check if caller is admin
(define-private (is-admin)
  (is-eq tx-sender (var-get admin))
)

;; Get an investor's effective voting power (own stake + delegated power)
(define-private (get-effective-voting-power (who principal))
  (let
    (
      (investor-data (default-to { stake: u0, registered-at: u0, active: false }
                       (map-get? investors who)))
      (extra-power (default-to u0 (map-get? delegated-power who)))
    )
    ;; If the investor has delegated their own stake away, own-stake = 0 for voting
    (if (is-some (map-get? delegations who))
      extra-power
      (+ (get stake investor-data) extra-power)
    )
  )
)

;; ============================================================================
;; PUBLIC FUNCTIONS - INVESTOR REGISTRATION
;; ============================================================================

;; Register as a new investor with a given stake amount
(define-public (register-investor (stake uint))
  (begin
    (asserts! (> stake u0) ERR_INVALID_STAKE)
    (asserts! (is-none (map-get? investors tx-sender)) ERR_ALREADY_REGISTERED)
    (map-set investors tx-sender
      {
        stake: stake,
        registered-at: stacks-block-height,
        active: true
      }
    )
    (var-set total-registered-stake (+ (var-get total-registered-stake) stake))
    (ok true)
  )
)

;; Update an existing investor's stake amount
(define-public (update-stake (new-stake uint))
  (let
    (
      (investor-data (unwrap! (map-get? investors tx-sender) ERR_NOT_REGISTERED))
      (old-stake (get stake investor-data))
    )
    (asserts! (> new-stake u0) ERR_INVALID_STAKE)
    (map-set investors tx-sender
      (merge investor-data { stake: new-stake })
    )
    ;; Update the global total stake
    (var-set total-registered-stake
      (+ (- (var-get total-registered-stake) old-stake) new-stake))
    ;; If this investor has delegated, update the delegate's received power
    (match (map-get? delegations tx-sender)
      delegate
        (let
          (
            (current-delegated (default-to u0 (map-get? delegated-power delegate)))
          )
          (map-set delegated-power delegate
            (+ (- current-delegated old-stake) new-stake))
          (ok true)
        )
      (ok true)
    )
  )
)

;; Deactivate investor registration (soft-delete, keeps history)
(define-public (deactivate-investor)
  (let
    (
      (investor-data (unwrap! (map-get? investors tx-sender) ERR_NOT_REGISTERED))
    )
    (map-set investors tx-sender
      (merge investor-data { active: false })
    )
    (var-set total-registered-stake
      (- (var-get total-registered-stake) (get stake investor-data)))
    (ok true)
  )
)

;; ============================================================================
;; PUBLIC FUNCTIONS - PROXY DELEGATION
;; ============================================================================

;; Delegate your voting power to another registered investor
(define-public (delegate-vote (delegate principal))
  (let
    (
      (investor-data (unwrap! (map-get? investors tx-sender) ERR_NOT_REGISTERED))
      (stake (get stake investor-data))
    )
    ;; Cannot delegate to yourself
    (asserts! (not (is-eq tx-sender delegate)) ERR_SELF_DELEGATION)
    ;; Delegate must be registered
    (asserts! (is-some (map-get? investors delegate)) ERR_DELEGATE_NOT_REGISTERED)
    ;; Cannot overwrite an existing delegation - must revoke first
    (asserts! (is-none (map-get? delegations tx-sender)) ERR_DELEGATION_EXISTS)
    ;; Prevent simple circular delegation (A->B then B->A)
    (asserts! (not (is-eq (default-to tx-sender (map-get? delegations delegate)) tx-sender))
              ERR_CIRCULAR_DELEGATION)
    ;; Record delegation
    (map-set delegations tx-sender delegate)
    ;; Add stake to delegate's received power
    (map-set delegated-power delegate
      (+ (default-to u0 (map-get? delegated-power delegate)) stake))
    (ok true)
  )
)

;; Revoke an existing delegation
(define-public (revoke-delegation)
  (let
    (
      (investor-data (unwrap! (map-get? investors tx-sender) ERR_NOT_REGISTERED))
      (stake (get stake investor-data))
      (delegate (unwrap! (map-get? delegations tx-sender) ERR_NO_DELEGATION))
      (current-delegated (default-to u0 (map-get? delegated-power delegate)))
    )
    ;; Remove the delegation record
    (map-delete delegations tx-sender)
    ;; Subtract stake from delegate's received power
    (map-set delegated-power delegate
      (if (>= current-delegated stake)
        (- current-delegated stake)
        u0
      )
    )
    (ok true)
  )
)

;; ============================================================================
;; PUBLIC FUNCTIONS - PROPOSALS & VOTING
;; ============================================================================

;; Create a new proposal (admin-only)
(define-public (create-proposal (title (string-ascii 80)) (duration uint))
  (let
    (
      (new-id (+ (var-get proposal-counter) u1))
    )
    (asserts! (is-admin) ERR_UNAUTHORIZED)
    (asserts! (> (len title) u0) ERR_INVALID_TITLE)
    (map-set proposals new-id
      {
        title: title,
        creator: tx-sender,
        status: STATUS_ACTIVE,
        created-at: stacks-block-height,
        end-height: (+ stacks-block-height duration),
        votes-for: u0,
        votes-against: u0,
        total-vote-power: u0
      }
    )
    (var-set proposal-counter new-id)
    (ok new-id)
  )
)

;; Cast a vote on an active proposal
(define-public (cast-vote (proposal-id uint) (in-favor bool))
  (let
    (
      (proposal (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
      (voter tx-sender)
      (power (get-effective-voting-power voter))
    )
    ;; Voter must be registered
    (asserts! (is-some (map-get? investors voter)) ERR_NOT_REGISTERED)
    ;; Proposal must be active
    (asserts! (is-eq (get status proposal) STATUS_ACTIVE) ERR_PROPOSAL_NOT_ACTIVE)
    ;; Proposal must not have expired
    (asserts! (<= stacks-block-height (get end-height proposal)) ERR_PROPOSAL_EXPIRED)
    ;; Voter must not have already voted
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: voter }))
              ERR_ALREADY_VOTED)
    ;; Must have positive voting power
    (asserts! (> power u0) ERR_NO_VOTING_POWER)
    ;; Record the vote
    (map-set votes
      { proposal-id: proposal-id, voter: voter }
      { vote-power: power, in-favor: in-favor }
    )
    ;; Update proposal tallies
    (map-set proposals proposal-id
      (merge proposal
        {
          votes-for: (if in-favor (+ (get votes-for proposal) power) (get votes-for proposal)),
          votes-against: (if in-favor (get votes-against proposal) (+ (get votes-against proposal) power)),
          total-vote-power: (+ (get total-vote-power proposal) power)
        }
      )
    )
    (ok true)
  )
)

;; Close a proposal (admin-only)
(define-public (close-proposal (proposal-id uint))
  (let
    (
      (proposal (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
    )
    (asserts! (is-admin) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status proposal) STATUS_ACTIVE) ERR_PROPOSAL_NOT_ACTIVE)
    (map-set proposals proposal-id
      (merge proposal { status: STATUS_CLOSED })
    )
    (ok true)
  )
)

;; ============================================================================
;; PUBLIC FUNCTIONS - BENEFICIAL OWNER VERIFICATION
;; ============================================================================

;; Admin attests that a given principal is a verified beneficial owner
(define-public (verify-owner (owner principal))
  (begin
    (asserts! (is-admin) ERR_UNAUTHORIZED)
    (asserts! (is-some (map-get? investors owner)) ERR_NOT_REGISTERED)
    (map-set verified-owners owner
      {
        verified: true,
        verified-at: stacks-block-height
      }
    )
    (ok true)
  )
)

;; Admin revokes beneficial-owner verification
(define-public (revoke-verification (owner principal))
  (begin
    (asserts! (is-admin) ERR_UNAUTHORIZED)
    (map-set verified-owners owner
      {
        verified: false,
        verified-at: stacks-block-height
      }
    )
    (ok true)
  )
)

;; ============================================================================
;; PUBLIC FUNCTIONS - ADMIN
;; ============================================================================

;; Transfer admin role to a new principal
(define-public (set-admin (new-admin principal))
  (begin
    (asserts! (is-admin) ERR_UNAUTHORIZED)
    (var-set admin new-admin)
    (ok true)
  )
)

;; ============================================================================
;; READ-ONLY FUNCTIONS
;; ============================================================================

;; Get investor details
(define-read-only (get-investor (who principal))
  (map-get? investors who)
)

;; Check whether a principal is registered and active
(define-read-only (is-registered (who principal))
  (match (map-get? investors who)
    data (get active data)
    false
  )
)

;; Get the delegate for a given investor (if any)
(define-read-only (get-delegate (who principal))
  (map-get? delegations who)
)

;; Get effective voting power of an investor
(define-read-only (get-voting-power (who principal))
  (get-effective-voting-power who)
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

;; Get the total number of proposals created
(define-read-only (get-proposal-count)
  (var-get proposal-counter)
)

;; Check if a voter has voted on a specific proposal
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Get beneficial-owner verification status
(define-read-only (is-verified-owner (who principal))
  (match (map-get? verified-owners who)
    data (get verified data)
    false
  )
)

;; Get full verification record
(define-read-only (get-verification (who principal))
  (map-get? verified-owners who)
)

;; Get total registered stake across all investors
(define-read-only (get-total-stake)
  (var-get total-registered-stake)
)

;; Get current admin
(define-read-only (get-admin)
  (var-get admin)
)

;; Check if a proposal passed (votes-for > votes-against)
(define-read-only (proposal-passed (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal (ok (> (get votes-for proposal) (get votes-against proposal)))
    ERR_PROPOSAL_NOT_FOUND
  )
)
