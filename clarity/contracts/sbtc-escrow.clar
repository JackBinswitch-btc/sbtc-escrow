;; Atomic Bitcoin Escrow
;; Trustless OTC trades with time-based escape hatches
;;
;; sBTC SUPERPOWER: Time-locked refunds with counterparty claims
;; Bitcoin scripts lack complex conditional paths - this requires Clarity

(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u102))
(define-constant ERR_NOT_EXPIRED (err u103))
(define-constant ERR_ALREADY_COMPLETED (err u104))
(define-constant ERR_ALREADY_CANCELLED (err u105))
(define-constant ERR_TRANSFER_FAILED (err u106))
(define-constant ERR_INVALID_DEADLINE (err u108))
(define-constant ERR_INVALID_AMOUNT (err u109))
(define-constant ERR_CANCEL_ALREADY_REQUESTED (err u110))
(define-constant ERR_CANCEL_NOT_REQUESTED (err u111))

;; Escrow states
(define-constant STATUS_PENDING u0)
(define-constant STATUS_COMPLETED u1)
(define-constant STATUS_CANCELLED u2)

;; Escrow structure
(define-map escrows
  uint ;; escrow-id
  {
    initiator: principal,
    counterparty: principal,
    sbtc-amount: uint,
    deadline: uint,
    status: uint,
    created-at: uint
  }
)

;; Track cancel requests per escrow — both parties must request before cancel executes
(define-map cancel-requests
  { escrow-id: uint, requester: principal }
  bool
)

(define-data-var next-escrow-id uint u0)

;; Create new escrow
;; Transfers sBTC from initiator to contract, locks until counterparty claims or deadline expires
(define-public (create-escrow
    (counterparty principal)
    (sbtc-amount uint)
    (deadline-blocks uint))
  (let
    ((escrow-id (var-get next-escrow-id)))

    ;; Validate inputs before any state changes or transfers
    (asserts! (>= deadline-blocks u10) ERR_INVALID_DEADLINE)
    (asserts! (> sbtc-amount u0) ERR_INVALID_AMOUNT)

    ;; Transfer sBTC from initiator to contract
    (try! (contract-call? .mock-sbtc transfer
      sbtc-amount
      tx-sender
      (as-contract tx-sender)
      none))

    ;; Create escrow record
    (map-set escrows escrow-id {
      initiator: tx-sender,
      counterparty: counterparty,
      sbtc-amount: sbtc-amount,
      deadline: (+ stacks-block-height deadline-blocks),
      status: STATUS_PENDING,
      created-at: stacks-block-height
    })

    ;; Increment ID counter
    (var-set next-escrow-id (+ escrow-id u1))

    (ok escrow-id)
  )
)

;; Complete escrow (counterparty claims funds)
;; Only the counterparty can call this to receive the sBTC
(define-public (complete-escrow (escrow-id uint))
  (let
    ((escrow (unwrap! (map-get? escrows escrow-id) ERR_NOT_FOUND)))

    ;; Verify escrow is pending
    (asserts! (is-eq (get status escrow) STATUS_PENDING) ERR_ALREADY_COMPLETED)

    ;; Only counterparty can complete (releases funds to them)
    (asserts! (is-eq tx-sender (get counterparty escrow)) ERR_UNAUTHORIZED)

    ;; Transfer sBTC from contract to counterparty
    ;; as-contract switches tx-sender to the contract principal for the inner call
    (try! (as-contract (contract-call? .mock-sbtc transfer
            (get sbtc-amount escrow)
            tx-sender
            (get counterparty escrow)
            none)))

    ;; Update escrow status
    (map-set escrows escrow-id
      (merge escrow {status: STATUS_COMPLETED}))

    (ok true)
  )
)

;; Cancel escrow after deadline (refund initiator)
;; Only the initiator can call this, and only after the deadline has passed
(define-public (cancel-expired-escrow (escrow-id uint))
  (let
    ((escrow (unwrap! (map-get? escrows escrow-id) ERR_NOT_FOUND)))

    ;; Verify escrow is pending
    (asserts! (is-eq (get status escrow) STATUS_PENDING) ERR_ALREADY_CANCELLED)

    ;; Verify deadline has passed
    (asserts! (>= stacks-block-height (get deadline escrow)) ERR_NOT_EXPIRED)

    ;; Verify caller is initiator
    (asserts! (is-eq tx-sender (get initiator escrow)) ERR_UNAUTHORIZED)

    ;; Refund sBTC from contract to initiator
    (try! (as-contract (contract-call? .mock-sbtc transfer
            (get sbtc-amount escrow)
            tx-sender
            (get initiator escrow)
            none)))

    ;; Update escrow status
    (map-set escrows escrow-id
      (merge escrow {status: STATUS_CANCELLED}))

    (ok true)
  )
)

;; Request mutual cancellation
;; Both the initiator and counterparty must call this before the escrow is cancelled.
;; When the second party calls, the escrow is automatically cancelled and funds refunded.
(define-public (request-cancel (escrow-id uint))
  (let
    ((escrow (unwrap! (map-get? escrows escrow-id) ERR_NOT_FOUND))
     (caller tx-sender)
     (initiator (get initiator escrow))
     (counterparty (get counterparty escrow))
     (other-party (if (is-eq caller initiator) counterparty initiator)))

    ;; Verify escrow is pending
    (asserts! (is-eq (get status escrow) STATUS_PENDING) ERR_ALREADY_CANCELLED)

    ;; Only initiator or counterparty can request cancellation
    (asserts! (or (is-eq caller initiator)
                  (is-eq caller counterparty))
      ERR_UNAUTHORIZED)

    ;; Caller must not have already requested
    (asserts! (not (default-to false (map-get? cancel-requests { escrow-id: escrow-id, requester: caller })))
      ERR_CANCEL_ALREADY_REQUESTED)

    ;; Record this party's cancel request
    (map-set cancel-requests { escrow-id: escrow-id, requester: caller } true)

    ;; Check if the other party has already requested cancellation
    (if (default-to false (map-get? cancel-requests { escrow-id: escrow-id, requester: other-party }))
      ;; Both parties agree — execute the cancellation
      (begin
        ;; Refund sBTC from contract to initiator
        (try! (as-contract (contract-call? .mock-sbtc transfer
                (get sbtc-amount escrow)
                tx-sender
                initiator
                none)))

        ;; Update escrow status
        (map-set escrows escrow-id
          (merge escrow {status: STATUS_CANCELLED}))

        ;; Clean up cancel requests
        (map-delete cancel-requests { escrow-id: escrow-id, requester: caller })
        (map-delete cancel-requests { escrow-id: escrow-id, requester: other-party })

        (ok true)
      )
      ;; Only one party so far — record request and wait
      (ok false)
    )
  )
)

;; Read-only functions

(define-read-only (get-escrow (escrow-id uint))
  (map-get? escrows escrow-id)
)

(define-read-only (get-cancel-request (escrow-id uint) (requester principal))
  (default-to false (map-get? cancel-requests { escrow-id: escrow-id, requester: requester }))
)

(define-read-only (is-expired (escrow-id uint))
  (match (map-get? escrows escrow-id)
    escrow (ok (>= stacks-block-height (get deadline escrow)))
    ERR_NOT_FOUND
  )
)

(define-read-only (blocks-until-deadline (escrow-id uint))
  (match (map-get? escrows escrow-id)
    escrow
      (if (>= stacks-block-height (get deadline escrow))
        (ok u0)
        (ok (- (get deadline escrow) stacks-block-height)))
    ERR_NOT_FOUND
  )
)

(define-read-only (get-status-string (status uint))
  (if (is-eq status STATUS_PENDING)
    "PENDING"
    (if (is-eq status STATUS_COMPLETED)
      "COMPLETED"
      "CANCELLED"))
)
