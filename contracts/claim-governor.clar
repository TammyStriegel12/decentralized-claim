;; claim-governor
;; Governance logic and proposal lifecycle for claim
;; Manages democratic decision-making for claims processing

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-CLAIM-NOT-FOUND (err u101))
(define-constant ERR-INVALID-STATUS (err u102))
(define-constant ERR-ALREADY-VOTED (err u103))
(define-constant ERR-VOTING-CLOSED (err u104))
(define-constant ERR-INSUFFICIENT-VOTES (err u105))
(define-constant ERR-CLAIM-EXPIRED (err u106))
(define-constant ERR-INVALID-AMOUNT (err u107))

;; Claim Status
(define-constant STATUS-SUBMITTED u1)
(define-constant STATUS-UNDER-REVIEW u2)
(define-constant STATUS-APPROVED u3)
(define-constant STATUS-REJECTED u4)
(define-constant STATUS-PAID u5)

;; Governance Parameters
(define-constant VOTING-PERIOD u144) ;; ~24 hours in blocks
(define-constant MIN-QUORUM u5)

;; Data Variables
(define-data-var claim-count uint u0)
(define-data-var reviewer-count uint u0)
(define-data-var quorum-threshold uint MIN-QUORUM)

;; Data Maps

;; Claims
(define-map claims
    uint
    {
        claimant: principal,
        claim-type: (string-ascii 50),
        description-hash: (buff 32),
        evidence-hash: (buff 32),
        amount: uint,
        yes-votes: uint,
        no-votes: uint,
        status: uint,
        submitted-at: uint,
        review-ends-at: uint,
        processed-at: (optional uint)
    }
)

;; Reviewer registry
(define-map reviewers
    principal
    {
        active: bool,
        claims-reviewed: uint,
        reputation: uint,
        registered-at: uint
    }
)

;; Review votes
(define-map reviews
    {claim-id: uint, reviewer: principal}
    {
        approved: bool,
        voting-power: uint,
        comment-hash: (buff 32),
        timestamp: uint
    }
)

;; Payment records
(define-map payments
    uint
    {
        payer: principal,
        paid-at: uint,
        transaction-hash: (buff 32)
    }
)

;; Claim disputes
(define-map disputes
    uint
    {
        disputer: principal,
        reason-hash: (buff 32),
        filed-at: uint,
        resolved: bool
    }
)

;; Read-only functions

(define-read-only (get-claim (claim-id uint))
    (map-get? claims claim-id)
)

(define-read-only (get-reviewer (reviewer principal))
    (map-get? reviewers reviewer)
)

(define-read-only (get-review (claim-id uint) (reviewer principal))
    (map-get? reviews {claim-id: claim-id, reviewer: reviewer})
)

(define-read-only (get-payment (claim-id uint))
    (map-get? payments claim-id)
)

(define-read-only (get-dispute (claim-id uint))
    (map-get? disputes claim-id)
)

(define-read-only (is-reviewer (reviewer principal))
    (match (map-get? reviewers reviewer)
        reviewer-data (get active reviewer-data)
        false
    )
)

(define-read-only (has-reviewed (claim-id uint) (reviewer principal))
    (is-some (map-get? reviews {claim-id: claim-id, reviewer: reviewer}))
)

(define-read-only (get-claim-count)
    (ok (var-get claim-count))
)

(define-read-only (get-reviewer-count)
    (ok (var-get reviewer-count))
)

(define-read-only (get-quorum)
    (ok (var-get quorum-threshold))
)

(define-read-only (is-review-active (claim-id uint))
    (match (map-get? claims claim-id)
        claim (and 
            (is-eq (get status claim) STATUS-UNDER-REVIEW)
            (<= stacks-block-height (get review-ends-at claim))
        )
        false
    )
)

;; Public functions

;; Register as a reviewer
(define-public (register-reviewer)
    (let
        (
            (caller tx-sender)
        )
        (asserts! (is-none (map-get? reviewers caller)) ERR-ALREADY-VOTED)
        (map-set reviewers caller {
            active: true,
            claims-reviewed: u0,
            reputation: u100,
            registered-at: stacks-block-height
        })
        (var-set reviewer-count (+ (var-get reviewer-count) u1))
        (ok true)
    )
)

;; Submit a claim
(define-public (submit-claim
    (claim-type (string-ascii 50))
    (description-hash (buff 32))
    (evidence-hash (buff 32))
    (amount uint))
    (let
        (
            (claim-id (var-get claim-count))
            (caller tx-sender)
        )
        (asserts! (> amount u0) ERR-INVALID-AMOUNT)
        
        (map-set claims claim-id {
            claimant: caller,
            claim-type: claim-type,
            description-hash: description-hash,
            evidence-hash: evidence-hash,
            amount: amount,
            yes-votes: u0,
            no-votes: u0,
            status: STATUS-SUBMITTED,
            submitted-at: stacks-block-height,
            review-ends-at: (+ stacks-block-height VOTING-PERIOD),
            processed-at: none
        })
        
        (var-set claim-count (+ claim-id u1))
        (ok claim-id)
    )
)

;; Start review process
(define-public (start-review (claim-id uint))
    (let
        (
            (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
        )
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-SUBMITTED) ERR-INVALID-STATUS)
        
        (map-set claims claim-id (merge claim {
            status: STATUS-UNDER-REVIEW,
            review-ends-at: (+ stacks-block-height VOTING-PERIOD)
        }))
        
        (ok true)
    )
)

;; Submit review
(define-public (submit-review (claim-id uint) (approve bool) (comment-hash (buff 32)))
    (let
        (
            (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
            (caller tx-sender)
            (reviewer-info (unwrap! (map-get? reviewers caller) ERR-NOT-AUTHORIZED))
        )
        (asserts! (get active reviewer-info) ERR-NOT-AUTHORIZED)
        (asserts! (is-review-active claim-id) ERR-VOTING-CLOSED)
        (asserts! (not (has-reviewed claim-id caller)) ERR-ALREADY-VOTED)
        
        ;; Record review
        (map-set reviews {claim-id: claim-id, reviewer: caller} {
            approved: approve,
            voting-power: u1,
            comment-hash: comment-hash,
            timestamp: stacks-block-height
        })
        
        ;; Update claim vote counts
        (if approve
            (map-set claims claim-id (merge claim {
                yes-votes: (+ (get yes-votes claim) u1)
            }))
            (map-set claims claim-id (merge claim {
                no-votes: (+ (get no-votes claim) u1)
            }))
        )
        
        ;; Update reviewer stats
        (map-set reviewers caller (merge reviewer-info {
            claims-reviewed: (+ (get claims-reviewed reviewer-info) u1)
        }))
        
        (ok true)
    )
)

;; Finalize claim after review period
(define-public (finalize-claim (claim-id uint))
    (let
        (
            (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
            (total-votes (+ (get yes-votes claim) (get no-votes claim)))
            (quorum (var-get quorum-threshold))
        )
        (asserts! (is-eq (get status claim) STATUS-UNDER-REVIEW) ERR-INVALID-STATUS)
        (asserts! (> stacks-block-height (get review-ends-at claim)) ERR-VOTING-CLOSED)
        
        ;; Check if quorum met and majority approved
        (let
            (
                (new-status (if (and 
                                (>= total-votes quorum)
                                (> (get yes-votes claim) (get no-votes claim)))
                            STATUS-APPROVED
                            STATUS-REJECTED))
            )
            (map-set claims claim-id (merge claim {
                status: new-status,
                processed-at: (some stacks-block-height)
            }))
            (ok new-status)
        )
    )
)

;; Process payment for approved claim
(define-public (process-payment (claim-id uint) (transaction-hash (buff 32)))
    (let
        (
            (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
            (caller tx-sender)
        )
        (asserts! (is-eq (get status claim) STATUS-APPROVED) ERR-INVALID-STATUS)
        (asserts! (is-eq caller CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        
        (map-set claims claim-id (merge claim {
            status: STATUS-PAID,
            processed-at: (some stacks-block-height)
        }))
        
        (map-set payments claim-id {
            payer: caller,
            paid-at: stacks-block-height,
            transaction-hash: transaction-hash
        })
        
        (ok true)
    )
)

;; File a dispute
(define-public (file-dispute (claim-id uint) (reason-hash (buff 32)))
    (let
        (
            (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
            (caller tx-sender)
        )
        (asserts! (is-eq caller (get claimant claim)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-REJECTED) ERR-INVALID-STATUS)
        
        (map-set disputes claim-id {
            disputer: caller,
            reason-hash: reason-hash,
            filed-at: stacks-block-height,
            resolved: false
        })
        
        (ok true)
    )
)

;; Resolve dispute
(define-public (resolve-dispute (claim-id uint) (approve bool))
    (let
        (
            (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
            (dispute (unwrap! (map-get? disputes claim-id) ERR-CLAIM-NOT-FOUND))
        )
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (not (get resolved dispute)) ERR-INVALID-STATUS)
        
        (map-set disputes claim-id (merge dispute {
            resolved: true
        }))
        
        (if approve
            (begin
                (map-set claims claim-id (merge claim {
                    status: STATUS-APPROVED
                }))
                (ok true)
            )
            (ok true)
        )
    )
)

;; Update quorum threshold
(define-public (update-quorum (new-quorum uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (> new-quorum u0) ERR-INVALID-AMOUNT)
        (var-set quorum-threshold new-quorum)
        (ok true)
    )
)

;; Deactivate reviewer
(define-public (deactivate-reviewer (reviewer principal))
    (let
        (
            (reviewer-info (unwrap! (map-get? reviewers reviewer) ERR-NOT-AUTHORIZED))
        )
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (map-set reviewers reviewer (merge reviewer-info {
            active: false
        }))
        (ok true)
    )
)
