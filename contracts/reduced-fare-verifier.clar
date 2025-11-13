;; reduced-fare-verifier
;; Smart contract for verifying eligibility, issuing discount cards, tracking enrollment, preventing fraud, and ensuring equitable access

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ALREADY-REGISTERED (err u101))
(define-constant ERR-NOT-FOUND (err u102))
(define-constant ERR-INVALID-AGE (err u103))
(define-constant ERR-CARD-EXPIRED (err u104))
(define-constant ERR-CARD-REVOKED (err u105))
(define-constant ERR-DUPLICATE-CARD (err u106))
(define-constant ERR-INVALID-STATUS (err u107))
(define-constant SENIOR-AGE-THRESHOLD u65)
(define-constant CARD-VALIDITY-PERIOD u31536000) ;; 1 year in seconds

;; Data Variables
(define-data-var total-applicants uint u0)
(define-data-var total-cards-issued uint u0)
(define-data-var total-fraud-reports uint u0)

;; Data Maps
(define-map applicants
  principal
  {
    name: (string-ascii 100),
    age: uint,
    has-disability: bool,
    registration-date: uint,
    is-verified: bool,
    verification-date: uint
  }
)

(define-map discount-cards
  uint
  {
    holder: principal,
    card-type: (string-ascii 20),
    issue-date: uint,
    expiration-date: uint,
    is-active: bool,
    is-revoked: bool
  }
)

(define-map card-by-holder
  principal
  uint
)

(define-map fraud-reports
  uint
  {
    reporter: principal,
    subject: principal,
    report-date: uint,
    description: (string-ascii 200),
    is-investigated: bool
  }
)

(define-map verifiers
  principal
  bool
)

(define-map enrollment-history
  { holder: principal, timestamp: uint }
  {
    action: (string-ascii 50),
    card-id: uint
  }
)

;; Private Functions
(define-private (is-verifier (address principal))
  (default-to false (map-get? verifiers address))
)

(define-private (is-senior (age uint))
  (>= age SENIOR-AGE-THRESHOLD)
)

(define-private (calculate-expiration (issue-date uint))
  (+ issue-date CARD-VALIDITY-PERIOD)
)

(define-private (is-eligible-for-discount (applicant-principal principal))
  (match (map-get? applicants applicant-principal)
    applicant-data
      (or 
        (is-senior (get age applicant-data))
        (get has-disability applicant-data)
      )
    false
  )
)

;; Public Functions

;; Initialize contract owner as verifier
(map-set verifiers CONTRACT-OWNER true)

;; Register new applicant
(define-public (register-applicant (name (string-ascii 100)) (age uint) (has-disability bool))
  (let
    (
      (applicant-principal tx-sender)
      (current-block-time (unwrap-panic (get-block-info? time u0)))
    )
    (asserts! (is-none (map-get? applicants applicant-principal)) ERR-ALREADY-REGISTERED)
    (asserts! (> age u0) ERR-INVALID-AGE)
    
    (map-set applicants applicant-principal {
      name: name,
      age: age,
      has-disability: has-disability,
      registration-date: current-block-time,
      is-verified: false,
      verification-date: u0
    })
    
    (var-set total-applicants (+ (var-get total-applicants) u1))
    (ok true)
  )
)

;; Verify applicant eligibility
(define-public (verify-eligibility (applicant-principal principal))
  (let
    (
      (current-block-time (unwrap-panic (get-block-info? time u0)))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-verifier tx-sender)) ERR-NOT-AUTHORIZED)
    
    (match (map-get? applicants applicant-principal)
      applicant-data
        (begin
          (map-set applicants applicant-principal
            (merge applicant-data {
              is-verified: true,
              verification-date: current-block-time
            })
          )
          (ok true)
        )
      ERR-NOT-FOUND
    )
  )
)

;; Issue discount card
(define-public (issue-card (applicant-principal principal) (card-type (string-ascii 20)))
  (let
    (
      (card-id (+ (var-get total-cards-issued) u1))
      (current-block-time (unwrap-panic (get-block-info? time u0)))
      (expiration (calculate-expiration current-block-time))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-verifier tx-sender)) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? card-by-holder applicant-principal)) ERR-DUPLICATE-CARD)
    
    (match (map-get? applicants applicant-principal)
      applicant-data
        (begin
          (asserts! (get is-verified applicant-data) ERR-NOT-AUTHORIZED)
          (asserts! (is-eligible-for-discount applicant-principal) ERR-NOT-AUTHORIZED)
          
          (map-set discount-cards card-id {
            holder: applicant-principal,
            card-type: card-type,
            issue-date: current-block-time,
            expiration-date: expiration,
            is-active: true,
            is-revoked: false
          })
          
          (map-set card-by-holder applicant-principal card-id)
          
          (map-set enrollment-history 
            { holder: applicant-principal, timestamp: current-block-time }
            { action: "card-issued", card-id: card-id }
          )
          
          (var-set total-cards-issued card-id)
          (ok card-id)
        )
      ERR-NOT-FOUND
    )
  )
)

;; Renew existing card
(define-public (renew-card (card-id uint))
  (let
    (
      (current-block-time (unwrap-panic (get-block-info? time u0)))
      (new-expiration (calculate-expiration current-block-time))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-verifier tx-sender)) ERR-NOT-AUTHORIZED)
    
    (match (map-get? discount-cards card-id)
      card-data
        (begin
          (asserts! (not (get is-revoked card-data)) ERR-CARD-REVOKED)
          (asserts! (is-eligible-for-discount (get holder card-data)) ERR-NOT-AUTHORIZED)
          
          (map-set discount-cards card-id
            (merge card-data {
              expiration-date: new-expiration,
              is-active: true
            })
          )
          
          (map-set enrollment-history 
            { holder: (get holder card-data), timestamp: current-block-time }
            { action: "card-renewed", card-id: card-id }
          )
          
          (ok true)
        )
      ERR-NOT-FOUND
    )
  )
)

;; Revoke card
(define-public (revoke-card (card-id uint) (reason (string-ascii 200)))
  (let
    (
      (current-block-time (unwrap-panic (get-block-info? time u0)))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-verifier tx-sender)) ERR-NOT-AUTHORIZED)
    
    (match (map-get? discount-cards card-id)
      card-data
        (begin
          (map-set discount-cards card-id
            (merge card-data {
              is-active: false,
              is-revoked: true
            })
          )
          
          (map-set enrollment-history 
            { holder: (get holder card-data), timestamp: current-block-time }
            { action: "card-revoked", card-id: card-id }
          )
          
          (ok true)
        )
      ERR-NOT-FOUND
    )
  )
)

;; Report fraud
(define-public (report-fraud (subject principal) (description (string-ascii 200)))
  (let
    (
      (report-id (+ (var-get total-fraud-reports) u1))
      (current-block-time (unwrap-panic (get-block-info? time u0)))
    )
    (map-set fraud-reports report-id {
      reporter: tx-sender,
      subject: subject,
      report-date: current-block-time,
      description: description,
      is-investigated: false
    })
    
    (var-set total-fraud-reports report-id)
    (ok report-id)
  )
)

;; Add verifier
(define-public (add-verifier (verifier-address principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set verifiers verifier-address true)
    (ok true)
  )
)

;; Remove verifier
(define-public (remove-verifier (verifier-address principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-delete verifiers verifier-address)
    (ok true)
  )
)

;; Read-Only Functions

;; Get applicant information
(define-read-only (get-applicant-info (applicant-principal principal))
  (map-get? applicants applicant-principal)
)

;; Get card status
(define-read-only (get-card-status (card-id uint))
  (map-get? discount-cards card-id)
)

;; Check if card is valid
(define-read-only (is-card-valid (card-id uint))
  (match (map-get? discount-cards card-id)
    card-data
      (let
        (
          (current-block-time (unwrap-panic (get-block-info? time u0)))
        )
        (and
          (get is-active card-data)
          (not (get is-revoked card-data))
          (< current-block-time (get expiration-date card-data))
        )
      )
    false
  )
)

;; Get card by holder
(define-read-only (get-card-by-holder (holder principal))
  (map-get? card-by-holder holder)
)

;; Check eligibility
(define-read-only (is-eligible (applicant-principal principal))
  (is-eligible-for-discount applicant-principal)
)

;; Get enrollment count
(define-read-only (get-enrollment-count)
  (ok (var-get total-applicants))
)

;; Get total cards issued
(define-read-only (get-total-cards-issued)
  (ok (var-get total-cards-issued))
)

;; Get fraud report
(define-read-only (get-fraud-report (report-id uint))
  (map-get? fraud-reports report-id)
)

;; Get total fraud reports
(define-read-only (get-total-fraud-reports)
  (ok (var-get total-fraud-reports))
)

;; Check if address is verifier
(define-read-only (check-verifier (address principal))
  (ok (is-verifier address))
)

;; Check for duplicate registration
(define-read-only (check-duplicate (applicant-principal principal))
  (is-some (map-get? applicants applicant-principal))
)

