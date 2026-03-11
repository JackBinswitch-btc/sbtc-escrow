;; Atomic Bitcoin Escrow
;; Trustless OTC trades with time-based escape hatches
;;
;; sBTC SUPERPOWER: Time-locked refunds with counterparty claims
;; Bitcoin scripts lack complex conditional paths - this requires Clarity
;;
;; CUSTODY MODEL:
;; - On create-escrow:  initiator transfers sBTC TO the contract address.
;;   get-contract-principal returns (as-contract tx-sender), which is the
;;   contract's own principal. Funds are held at this address.
;; - On complete/cancel: the contract transfers sBTC FROM itself TO the recipient.
;;   Inside as-contract, tx-sender becomes the contract principal (the custodian).
;;   Passing tx-sender as the sender argument inside as-contract is correct
;;   because the contract holds the escrowed balance and is the authorized sender.

(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u102))
(define-constant ERR_NOT_EXPIRED (err u103))
(define-constant ERR_ALREADY_COMPLETED (err u104))
(define-constant ERR_ALREADY_CANCELLED (err u105))
(define-constant ERR_TRANSFER_FAILED (err u106))
(define-constant ERR_INVALID_DEADLINE (err u108))
(define-constant ERR_INVALID_AMOUNT (err u109))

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

(define-data-var next-escrow-id uint u0)

;; Returns the contract's own principal address.
;; Used as the deposit destination in create-escrow so funds are held
;; by the contract (the custodian) rather than any individual user.
(define-private (get-contract-principal)
  (as-contract tx-sender)
)

;; Create new escrow
;; Transfers sBTC from initiator to contract, locks until counterparty claims or deadline expires
(define-public (create-escrow
    (counterparty principal)
    (sbtc-amount uint)
    (deadline-blocks uint))
  (let
    ((escrow-id (var-get next-escrow-id))
     (contract-principal (get-contract-principal)))

    ;; Validate inputs before any state changes or transfers
    (asserts! (>= deadline-blocks u10) ERR_INVALID_DEADLINE)
    (asserts! (> sbtc-amount u0) ERR_INVALID_AMOUNT)

    ;; Transfer sBTC from initiator (tx-sender = caller) to this contract.
    ;; contract-principal is this contract's address; it acts as the custodian.
    (try! (contract-call? .mock-sbtc transfer
      sbtc-amount
      tx-sender
      contract-principal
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

    ;; Transfer sBTC from contract to counterparty.
    ;; Inside as-contract, tx-sender becomes the contract principal.
    ;; The contract holds the escrowed funds, so tx-sender is the correct sender.
    (try! (as-contract
      (contract-call? .mock-sbtc transfer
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

    ;; Refund sBTC from contract to initiator.
    ;; Inside as-contract, tx-sender becomes the contract principal.
    ;; The contract holds the escrowed funds, so tx-sender is the correct sender.
    (try! (as-contract
      (contract-call? .mock-sbtc transfer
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

;; Mutual cancellation (either party can initiate, refunds initiator)
;; Allows both parties to agree to cancel before the deadline
(define-public (mutual-cancel (escrow-id uint))
  (let
    ((escrow (unwrap! (map-get? escrows escrow-id) ERR_NOT_FOUND)))

    ;; Verify escrow is pending
    (asserts! (is-eq (get status escrow) STATUS_PENDING) ERR_ALREADY_CANCELLED)

    ;; Only initiator or counterparty can cancel
    (asserts! (or (is-eq tx-sender (get initiator escrow))
                  (is-eq tx-sender (get counterparty escrow)))
      ERR_UNAUTHORIZED)

    ;; Refund sBTC from contract to initiator.
    ;; Inside as-contract, tx-sender becomes the contract principal.
    ;; The contract holds the escrowed funds, so tx-sender is the correct sender.
    (try! (as-contract
      (contract-call? .mock-sbtc transfer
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

;; Read-only functions

(define-read-only (get-escrow (escrow-id uint))
  (map-get? escrows escrow-id)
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
