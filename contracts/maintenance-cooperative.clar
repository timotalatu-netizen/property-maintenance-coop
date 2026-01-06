;; Property Maintenance Cooperative Smart Contract
;; Enables homeowners to pool funds and collectively manage shared facility maintenance

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-member (err u101))
(define-constant err-already-member (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-proposal-not-found (err u105))
(define-constant err-already-voted (err u106))
(define-constant err-voting-closed (err u107))
(define-constant err-proposal-not-approved (err u108))
(define-constant err-proposal-already-executed (err u109))
(define-constant err-invalid-proposal (err u110))
(define-constant err-unauthorized (err u111))
(define-constant err-invalid-address (err u112))

;; Token ratio: 1 STX contribution = 100 cooperative tokens
(define-constant token-ratio u100)

;; Voting parameters
(define-constant voting-period u1008) ;; approximately 7 days in blocks
(define-constant quorum-percentage u51) ;; 51% required for approval

;; Data Variables
(define-data-var treasury-balance uint u0)
(define-data-var total-members uint u0)
(define-data-var total-tokens-minted uint u0)
(define-data-var proposal-counter uint u0)
(define-data-var contract-active bool true)

;; Member data structure
(define-map members
    principal
    {
        property-id: (string-ascii 50),
        tokens: uint,
        total-contributed: uint,
        join-block: uint,
        active: bool
    }
)

;; Proposal data structure
(define-map proposals
    uint
    {
        proposer: principal,
        title: (string-utf8 100),
        description: (string-utf8 500),
        amount: uint,
        recipient: principal,
        votes-for: uint,
        votes-against: uint,
        start-block: uint,
        end-block: uint,
        executed: bool,
        approved: bool
    }
)

;; Vote tracking
(define-map votes
    {proposal-id: uint, voter: principal}
    {vote: bool, tokens-used: uint}
)

;; Member contribution history
(define-map contribution-history
    {member: principal, contribution-id: uint}
    {amount: uint, block-height: uint, tokens-received: uint}
)

(define-map member-contribution-count principal uint)

;; Read-only functions

(define-read-only (get-treasury-balance)
    (ok (var-get treasury-balance))
)

(define-read-only (get-member-info (member principal))
    (ok (map-get? members member))
)

(define-read-only (get-member-tokens (member principal))
    (ok (get tokens (default-to 
        {property-id: "", tokens: u0, total-contributed: u0, join-block: u0, active: false}
        (map-get? members member)
    )))
)

(define-read-only (is-member (address principal))
    (ok (is-some (map-get? members address)))
)

(define-read-only (get-total-members)
    (ok (var-get total-members))
)

(define-read-only (get-total-tokens)
    (ok (var-get total-tokens-minted))
)

(define-read-only (get-proposal (proposal-id uint))
    (ok (map-get? proposals proposal-id))
)

(define-read-only (get-proposal-count)
    (ok (var-get proposal-counter))
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
    (ok (map-get? votes {proposal-id: proposal-id, voter: voter}))
)

(define-read-only (calculate-tokens (amount uint))
    (ok (* amount token-ratio))
)

(define-read-only (check-voting-active (proposal-id uint) (current-height uint))
    (match (map-get? proposals proposal-id)
        proposal (ok (and 
            (< current-height (get end-block proposal))
            (not (get executed proposal))
        ))
        (ok false)
    )
)

(define-read-only (get-contract-status)
    (ok (var-get contract-active))
)

(define-read-only (get-member-contribution (member principal) (contribution-id uint))
    (ok (map-get? contribution-history {member: member, contribution-id: contribution-id}))
)

(define-read-only (get-member-contribution-total (member principal))
    (ok (default-to u0 (map-get? member-contribution-count member)))
)

;; Public functions

(define-public (join-cooperative (property-id (string-ascii 50)))
    (let
        (
            (caller tx-sender)
        )
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (is-none (map-get? members caller)) err-already-member)
        (asserts! (> (len property-id) u0) err-invalid-proposal)
        
        (map-set members caller {
            property-id: property-id,
            tokens: u0,
            total-contributed: u0,
            join-block: stacks-block-height,
            active: true
        })
        
        (var-set total-members (+ (var-get total-members) u1))
        (ok true)
    )
)

(define-public (contribute-funds (amount uint))
    (let
        (
            (caller tx-sender)
            (member-data (unwrap! (map-get? members caller) err-not-member))
            (tokens-to-mint (* amount token-ratio))
            (current-contribution-count (default-to u0 (map-get? member-contribution-count caller)))
        )
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (get active member-data) err-not-member)
        
        ;; Transfer STX to contract
        (try! (stx-transfer? amount caller (as-contract tx-sender)))
        
        ;; Update treasury
        (var-set treasury-balance (+ (var-get treasury-balance) amount))
        
        ;; Update member data
        (map-set members caller (merge member-data {
            tokens: (+ (get tokens member-data) tokens-to-mint),
            total-contributed: (+ (get total-contributed member-data) amount)
        }))
        
        ;; Record contribution history
        (map-set contribution-history 
            {member: caller, contribution-id: current-contribution-count}
            {amount: amount, block-height: stacks-block-height, tokens-received: tokens-to-mint}
        )
        (map-set member-contribution-count caller (+ current-contribution-count u1))
        
        ;; Update total tokens minted
        (var-set total-tokens-minted (+ (var-get total-tokens-minted) tokens-to-mint))
        
        (ok tokens-to-mint)
    )
)

(define-public (submit-proposal 
    (title (string-utf8 100))
    (description (string-utf8 500))
    (amount uint)
    (recipient principal)
)
    (let
        (
            (caller tx-sender)
            (member-data (unwrap! (map-get? members caller) err-not-member))
            (new-proposal-id (+ (var-get proposal-counter) u1))
        )
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (get active member-data) err-not-member)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (> (len title) u0) err-invalid-proposal)
        (asserts! (<= amount (var-get treasury-balance)) err-insufficient-funds)
        
        (map-set proposals new-proposal-id {
            proposer: caller,
            title: title,
            description: description,
            amount: amount,
            recipient: recipient,
            votes-for: u0,
            votes-against: u0,
            start-block: stacks-block-height,
            end-block: (+ stacks-block-height voting-period),
            executed: false,
            approved: false
        })
        
        (var-set proposal-counter new-proposal-id)
        (ok new-proposal-id)
    )
)

(define-public (cast-vote (proposal-id uint) (support bool))
    (let
        (
            (caller tx-sender)
            (member-data (unwrap! (map-get? members caller) err-not-member))
            (proposal (unwrap! (map-get? proposals proposal-id) err-proposal-not-found))
            (member-tokens (get tokens member-data))
        )
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (get active member-data) err-not-member)
        (asserts! (> member-tokens u0) err-invalid-amount)
        (asserts! (is-none (map-get? votes {proposal-id: proposal-id, voter: caller})) err-already-voted)
        (asserts! (< stacks-block-height (get end-block proposal)) err-voting-closed)
        (asserts! (not (get executed proposal)) err-proposal-already-executed)
        
        ;; Record vote
        (map-set votes {proposal-id: proposal-id, voter: caller} {
            vote: support,
            tokens-used: member-tokens
        })
        
        ;; Update proposal vote counts
        (map-set proposals proposal-id (merge proposal {
            votes-for: (if support 
                (+ (get votes-for proposal) member-tokens)
                (get votes-for proposal)
            ),
            votes-against: (if support
                (get votes-against proposal)
                (+ (get votes-against proposal) member-tokens)
            )
        }))
        
        (ok true)
    )
)

(define-public (execute-proposal (proposal-id uint))
    (let
        (
            (proposal (unwrap! (map-get? proposals proposal-id) err-proposal-not-found))
            (total-votes (+ (get votes-for proposal) (get votes-against proposal)))
            (approval-threshold (/ (* (var-get total-tokens-minted) quorum-percentage) u100))
        )
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (>= stacks-block-height (get end-block proposal)) err-voting-closed)
        (asserts! (not (get executed proposal)) err-proposal-already-executed)
        (asserts! (>= (get votes-for proposal) approval-threshold) err-proposal-not-approved)
        (asserts! (> (get votes-for proposal) (get votes-against proposal)) err-proposal-not-approved)
        
        ;; Transfer funds to recipient
        (try! (as-contract (stx-transfer? (get amount proposal) tx-sender (get recipient proposal))))
        
        ;; Update treasury
        (var-set treasury-balance (- (var-get treasury-balance) (get amount proposal)))
        
        ;; Mark proposal as executed and approved
        (map-set proposals proposal-id (merge proposal {
            executed: true,
            approved: true
        }))
        
        (ok true)
    )
)

(define-public (deactivate-membership)
    (let
        (
            (caller tx-sender)
            (member-data (unwrap! (map-get? members caller) err-not-member))
        )
        (asserts! (get active member-data) err-not-member)
        
        (map-set members caller (merge member-data {active: false}))
        (ok true)
    )
)

(define-public (reactivate-membership)
    (let
        (
            (caller tx-sender)
            (member-data (unwrap! (map-get? members caller) err-not-member))
        )
        (asserts! (not (get active member-data)) err-already-member)
        
        (map-set members caller (merge member-data {active: true}))
        (ok true)
    )
)

;; Admin functions

(define-public (toggle-contract-status)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-active (not (var-get contract-active)))
        (ok (var-get contract-active))
    )
)

(define-public (emergency-withdraw (amount uint) (recipient principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= amount (var-get treasury-balance)) err-insufficient-funds)
        
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        (var-set treasury-balance (- (var-get treasury-balance) amount))
        (ok true)
    )
)

