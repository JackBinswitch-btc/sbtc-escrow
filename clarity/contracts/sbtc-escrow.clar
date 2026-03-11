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
(define-constant ERR_CANCEL_NOT_PROPOSED (err u110))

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

;; Two-step mutual cancellation: tracks which party has proposed a cancel.
;; The first party calls propose-cancel; the second party calls confirm-cancel.
(define-map cancel-proposals
  uint ;; escrow-id
  principal ;; the party who proposed the cancel
)

(define-data-var next-escrow-id uint u0)

;; Create new escrow
;; Transfers sBTC from initiator to contract, locks until counterparty claims or deadline expires
(define-public (create-escrow
    (counterparty principal)
    (sbtc-amount uint)
    (deadline-blocks uint))
  (let
    ((escrow-id (var-get next-escrow-id))
     ;; Capture contract address outside as-contract so recipient is unambiguous
     (contract-address (as-contract tx-sender)))

    ;; Validate inputs before any state changes or transfers
    (asserts! (>= deadline-blocks u10) ERR_INVALID_DEADLINE)
    (asserts! (> sbtc-amount u0) ERR_INVALID_AMOUNT)

    ;; Transfer sBTC from initiator to contract.
    ;; tx-sender here is the initiator (the external caller).
    ;; contract-address is the escrow contract principal, which will hold the tokens.
    (try! (contract-call? .mock-sbtc transfer
      sbtc-amount
      tx-sender
      contract-address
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
    ((escrow (unwrap! (map-get? escrows escrow-id) ERR_NOT_FOUND))
     ;; Capture recipient before entering as-contract, where tx-sender changes
     (recipient (get counterparty escrow)))

    ;; Verify escrow is pending
    (asserts! (is-eq (get status escrow) STATUS_PENDING) ERR_ALREADY_COMPLETED)

    ;; Only counterparty can complete (releases funds to them)
    (asserts! (is-eq tx-sender recipient) ERR_UNAUTHORIZED)

    ;; Transfer sBTC from contract to counterparty.
    ;; as-contract sets tx-sender to the contract principal, authorising the transfer
    ;; from the contract's custody. recipient is bound above and unaffected by
    ;; the context switch.
    (try! (as-contract
      (contract-call? .mock-sbtc transfer
        (get sbtc-amount escrow)
        tx-sender
        recipient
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
    ((escrow (unwrap! (map-get? escrows escrow-id) ERR_NOT_FOUND))
     ;; Capture refund recipient before entering as-contract
     (refund-to (get initiator escrow)))

    ;; Verify escrow is pending
    (asserts! (is-eq (get status escrow) STATUS_PENDING) ERR_ALREADY_CANCELLED)

    ;; Verify deadline has passed
    (asserts! (>= stacks-block-height (get deadline escrow)) ERR_NOT_EXPIRED)

    ;; Verify caller is initiator
    (asserts! (is-eq tx-sender refund-to) ERR_UNAUTHORIZED)

    ;; Refund sBTC from contract to initiator.
    ;; as-contract sets tx-sender to the contract principal, authorising the transfer
    ;; from the contract's custody. refund-to is bound above and unaffected.
    (try! (as-contract
      (contract-call? .mock-sbtc transfer
        (get sbtc-amount escrow)
        tx-sender
        refund-to
        none)))

    ;; Update escrow status
    (map-set escrows escrow-id
      (merge escrow {status: STATUS_CANCELLED}))

    (ok true)
  )
)

;; Propose mutual cancellation (first step of two-step cancel)
;; Either the initiator or counterparty may call this.
;; Stores the proposal; the OTHER party must call confirm-cancel to execute.
;; Fixes issue #4: mutual-cancel previously allowed either party to cancel alone.
(define-public (propose-cancel (escrow-id uint))
  (let
    ((escrow (unwrap! (map-get? escrows escrow-id) ERR_NOT_FOUND)))

    ;; Verify escrow is pending
    (asserts! (is-eq (get status escrow) STATUS_PENDING) ERR_ALREADY_CANCELLED)

    ;; Only initiator or counterparty may propose
    (asserts! (or (is-eq tx-sender (get initiator escrow))
                  (is-eq tx-sender (get counterparty escrow)))
      ERR_UNAUTHORIZED)

    ;; Record this party's proposal (overwrites if called again by same or other party)
    (map-set cancel-proposals escrow-id tx-sender)

    (ok true)
  )
)

;; Confirm mutual cancellation (second step of two-step cancel)
;; Must be called by the party who did NOT call propose-cancel.
;; Only when BOTH parties have consented does the refund execute.
(define-public (confirm-cancel (escrow-id uint))
  (let
    ((escrow (unwrap! (map-get? escrows escrow-id) ERR_NOT_FOUND))
     (proposer (unwrap! (map-get? cancel-proposals escrow-id) ERR_CANCEL_NOT_PROPOSED))
     ;; Capture refund recipient before entering as-contract
     (refund-to (get initiator escrow)))

    ;; Verify escrow is pending
    (asserts! (is-eq (get status escrow) STATUS_PENDING) ERR_ALREADY_CANCELLED)

    ;; Caller must be a party to the escrow
    (asserts! (or (is-eq tx-sender (get initiator escrow))
                  (is-eq tx-sender (get counterparty escrow)))
      ERR_UNAUTHORIZED)

    ;; Caller must be the OTHER party (not the one who proposed)
    (asserts! (not (is-eq tx-sender proposer)) ERR_UNAUTHORIZED)

    ;; Both parties have now consented — refund sBTC to initiator.
    ;; as-contract sets tx-sender to the contract principal, authorising the transfer
    ;; from the contract's custody. refund-to is bound above and unaffected.
    (try! (as-contract
      (contract-call? .mock-sbtc transfer
        (get sbtc-amount escrow)
        tx-sender
        refund-to
        none)))

    ;; Clean up the proposal record
    (map-delete cancel-proposals escrow-id)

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

(define-read-only (get-cancel-proposal (escrow-id uint))
  (map-get? cancel-proposals escrow-id)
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
