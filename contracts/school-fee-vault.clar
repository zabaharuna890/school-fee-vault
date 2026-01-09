;; title: school-fee-vault
;; version: 1.0.0
;; summary: Tokenized school fee savings plan for daily parental contributions
;; description: A decentralized savings platform enabling parents to accumulate educational funds through systematic daily deposits

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-unauthorized (err u105))
(define-constant err-invalid-target (err u106))
(define-constant err-account-inactive (err u107))
(define-constant err-withdrawal-failed (err u108))
(define-constant err-deposit-failed (err u109))
(define-constant err-invalid-child-name (err u110))
(define-constant err-target-reached (err u111))
(define-constant err-paused (err u112))

(define-constant minimum-deposit u1000000) ;; 1 STX in micro-STX
(define-constant maximum-withdrawal u1000000000000) ;; 1M STX

;; Data Variables
(define-data-var total-accounts uint u0)
(define-data-var total-deposits-made uint u0)
(define-data-var total-value-locked uint u0)
(define-data-var contract-paused bool false)
(define-data-var platform-fee-percentage uint u2) ;; 2% fee
(define-data-var accumulated-fees uint u0)

;; Data Maps
(define-map savings-accounts
  { account-id: uint }
  {
    parent: principal,
    child-name: (string-ascii 50),
    balance: uint,
    daily-target: uint,
    total-deposited: uint,
    savings-goal: uint,
    created-at: uint,
    last-deposit: uint,
    deposit-count: uint,
    status: (string-ascii 20),
    withdrawal-count: uint,
    total-withdrawn: uint
  }
)

(define-map parent-accounts
  { parent: principal }
  {
    account-ids: (list 10 uint),
    total-children: uint,
    total-saved: uint,
    member-since: uint,
    last-activity: uint
  }
)

(define-map deposit-history
  { account-id: uint, deposit-index: uint }
  {
    amount: uint,
    timestamp: uint,
    block-height: uint,
    depositor: principal,
    balance-after: uint
  }
)

(define-map withdrawal-history
  { account-id: uint, withdrawal-index: uint }
  {
    amount: uint,
    timestamp: uint,
    block-height: uint,
    recipient: principal,
    balance-after: uint,
    reason: (string-ascii 100)
  }
)

(define-map account-milestones
  { account-id: uint }
  {
    milestone-25: bool,
    milestone-50: bool,
    milestone-75: bool,
    milestone-100: bool,
    first-deposit-date: uint,
    goal-reached-date: (optional uint)
  }
)

;; Private Functions
(define-private (calculate-fee (amount uint))
  (/ (* amount (var-get platform-fee-percentage)) u100)
)

(define-private (update-total-value-locked (change int))
  (let
    (
      (current-tvl (var-get total-value-locked))
    )
    (if (>= change 0)
      (var-set total-value-locked (+ current-tvl (to-uint change)))
      (var-set total-value-locked (- current-tvl (to-uint (* change -1))))
    )
  )
)

(define-private (check-milestone (account-id uint) (balance uint) (goal uint) (height uint))
  (let
    (
      (progress-percentage (if (> goal u0) (/ (* balance u100) goal) u0))
      (milestones (default-to 
        { milestone-25: false, milestone-50: false, milestone-75: false, 
          milestone-100: false, first-deposit-date: u0, 
          goal-reached-date: none }
        (map-get? account-milestones { account-id: account-id })
      ))
    )
    (map-set account-milestones
      { account-id: account-id }
      (merge milestones {
        milestone-25: (or (get milestone-25 milestones) (>= progress-percentage u25)),
        milestone-50: (or (get milestone-50 milestones) (>= progress-percentage u50)),
        milestone-75: (or (get milestone-75 milestones) (>= progress-percentage u75)),
        milestone-100: (or (get milestone-100 milestones) (>= progress-percentage u100)),
        goal-reached-date: (if (and (>= progress-percentage u100) (is-none (get goal-reached-date milestones)))
          (some height)
          (get goal-reached-date milestones)
        )
      })
    )
  )
)

(define-private (record-deposit (account-id uint) (amount uint) (new-balance uint) (height uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) false))
      (deposit-index (get deposit-count account))
    )
    (map-set deposit-history
      { account-id: account-id, deposit-index: deposit-index }
      {
        amount: amount,
        timestamp: height,
        block-height: height,
        depositor: tx-sender,
        balance-after: new-balance
      }
    )
    true
  )
)

(define-private (record-withdrawal (account-id uint) (amount uint) (new-balance uint) (reason (string-ascii 100)) (height uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) false))
      (withdrawal-index (get withdrawal-count account))
    )
    (map-set withdrawal-history
      { account-id: account-id, withdrawal-index: withdrawal-index }
      {
        amount: amount,
        timestamp: height,
        block-height: height,
        recipient: tx-sender,
        balance-after: new-balance,
        reason: reason
      }
    )
    true
  )
)

;; Public Functions
(define-public (create-savings-account (child-name (string-ascii 50)) (daily-target uint) (savings-goal uint))
  (let
    (
      (new-account-id (+ (var-get total-accounts) u1))
      (parent-data (map-get? parent-accounts { parent: tx-sender }))
      (current-height stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (> (len child-name) u0) err-invalid-child-name)
    (asserts! (>= daily-target minimum-deposit) err-invalid-amount)
    (asserts! (> savings-goal u0) err-invalid-target)
    
    ;; Create savings account
    (map-set savings-accounts
      { account-id: new-account-id }
      {
        parent: tx-sender,
        child-name: child-name,
        balance: u0,
        daily-target: daily-target,
        total-deposited: u0,
        savings-goal: savings-goal,
        created-at: current-height,
        last-deposit: u0,
        deposit-count: u0,
        status: "active",
        withdrawal-count: u0,
        total-withdrawn: u0
      }
    )
    
    ;; Update parent account
    (match parent-data
      existing-parent
        (map-set parent-accounts
          { parent: tx-sender }
          {
            account-ids: (unwrap! (as-max-len? (append (get account-ids existing-parent) new-account-id) u10) err-owner-only),
            total-children: (+ (get total-children existing-parent) u1),
            total-saved: (get total-saved existing-parent),
            member-since: (get member-since existing-parent),
            last-activity: current-height
          }
        )
      (map-set parent-accounts
        { parent: tx-sender }
        {
          account-ids: (list new-account-id),
          total-children: u1,
          total-saved: u0,
          member-since: current-height,
          last-activity: current-height
        }
      )
    )
    
    ;; Initialize milestones
    (map-set account-milestones
      { account-id: new-account-id }
      {
        milestone-25: false,
        milestone-50: false,
        milestone-75: false,
        milestone-100: false,
        first-deposit-date: u0,
        goal-reached-date: none
      }
    )
    
    (var-set total-accounts new-account-id)
    (ok new-account-id)
  )
)

(define-public (deposit-to-account (account-id uint) (amount uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
      (parent-data (unwrap! (map-get? parent-accounts { parent: (get parent account) }) err-not-found))
      (fee (calculate-fee amount))
      (net-amount (- amount fee))
      (new-balance (+ (get balance account) net-amount))
      (current-height stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (>= amount minimum-deposit) err-invalid-amount)
    (asserts! (is-eq (get status account) "active") err-account-inactive)
    
    ;; Transfer STX from sender
    (unwrap! (stx-transfer? amount tx-sender (as-contract tx-sender)) err-deposit-failed)
    
    ;; Update account
    (map-set savings-accounts
      { account-id: account-id }
      (merge account {
        balance: new-balance,
        total-deposited: (+ (get total-deposited account) net-amount),
        last-deposit: current-height,
        deposit-count: (+ (get deposit-count account) u1)
      })
    )
    
    ;; Update parent account
    (map-set parent-accounts
      { parent: (get parent account) }
      (merge parent-data {
        total-saved: (+ (get total-saved parent-data) net-amount),
        last-activity: current-height
      })
    )
    
    ;; Record deposit
    (record-deposit account-id net-amount new-balance current-height)
    
    ;; Check milestones
    (check-milestone account-id new-balance (get savings-goal account) current-height)
    
    ;; Update globals
    (var-set total-deposits-made (+ (var-get total-deposits-made) u1))
    (var-set accumulated-fees (+ (var-get accumulated-fees) fee))
    (update-total-value-locked (to-int net-amount))
    
    (ok new-balance)
  )
)

(define-public (withdraw-from-account (account-id uint) (amount uint) (reason (string-ascii 100)))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
      (new-balance (- (get balance account) amount))
      (current-height stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (is-eq tx-sender (get parent account)) err-unauthorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount maximum-withdrawal) err-invalid-amount)
    (asserts! (>= (get balance account) amount) err-insufficient-balance)
    (asserts! (is-eq (get status account) "active") err-account-inactive)
    
    ;; Transfer STX to parent
    (unwrap! (as-contract (stx-transfer? amount tx-sender (get parent account))) err-withdrawal-failed)
    
    ;; Update account
    (map-set savings-accounts
      { account-id: account-id }
      (merge account {
        balance: new-balance,
        withdrawal-count: (+ (get withdrawal-count account) u1),
        total-withdrawn: (+ (get total-withdrawn account) amount)
      })
    )
    
    ;; Record withdrawal
    (record-withdrawal account-id amount new-balance reason current-height)
    
    ;; Update total value locked
    (update-total-value-locked (* -1 (to-int amount)))
    
    (ok new-balance)
  )
)

(define-public (update-daily-target (account-id uint) (new-target uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get parent account)) err-unauthorized)
    (asserts! (>= new-target minimum-deposit) err-invalid-amount)
    
    (map-set savings-accounts
      { account-id: account-id }
      (merge account { daily-target: new-target })
    )
    (ok true)
  )
)

(define-public (update-savings-goal (account-id uint) (new-goal uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get parent account)) err-unauthorized)
    (asserts! (> new-goal u0) err-invalid-target)
    
    (map-set savings-accounts
      { account-id: account-id }
      (merge account { savings-goal: new-goal })
    )
    (ok true)
  )
)

(define-public (deactivate-account (account-id uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get parent account)) err-unauthorized)
    (asserts! (is-eq (get balance account) u0) err-insufficient-balance)
    
    (map-set savings-accounts
      { account-id: account-id }
      (merge account { status: "inactive" })
    )
    (ok true)
  )
)

(define-public (reactivate-account (account-id uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get parent account)) err-unauthorized)
    (asserts! (is-eq (get status account) "inactive") err-already-exists)
    
    (map-set savings-accounts
      { account-id: account-id }
      (merge account { status: "active" })
    )
    (ok true)
  )
)

(define-public (toggle-contract-pause)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused (not (var-get contract-paused)))
    (ok (var-get contract-paused))
  )
)

(define-public (update-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u10) err-invalid-amount)
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)

(define-public (withdraw-accumulated-fees)
  (let
    (
      (fees (var-get accumulated-fees))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> fees u0) err-insufficient-balance)
    
    (unwrap! (as-contract (stx-transfer? fees tx-sender contract-owner)) err-withdrawal-failed)
    (var-set accumulated-fees u0)
    (ok fees)
  )
)

;; Read-Only Functions
(define-read-only (get-account-details (account-id uint))
  (ok (map-get? savings-accounts { account-id: account-id }))
)

(define-read-only (get-parent-summary (parent principal))
  (ok (map-get? parent-accounts { parent: parent }))
)

(define-read-only (get-account-balance (account-id uint))
  (ok (get balance (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found)))
)

(define-read-only (get-deposit-record (account-id uint) (deposit-index uint))
  (ok (map-get? deposit-history { account-id: account-id, deposit-index: deposit-index }))
)

(define-read-only (get-withdrawal-record (account-id uint) (withdrawal-index uint))
  (ok (map-get? withdrawal-history { account-id: account-id, withdrawal-index: withdrawal-index }))
)

(define-read-only (get-account-milestones (account-id uint))
  (ok (map-get? account-milestones { account-id: account-id }))
)

(define-read-only (get-savings-progress (account-id uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
      (balance (get balance account))
      (goal (get savings-goal account))
    )
    (ok {
      balance: balance,
      goal: goal,
      progress-percentage: (if (> goal u0) (/ (* balance u100) goal) u0),
      remaining: (if (> goal balance) (- goal balance) u0)
    })
  )
)

(define-read-only (get-total-accounts)
  (ok (var-get total-accounts))
)

(define-read-only (get-total-deposits)
  (ok (var-get total-deposits-made))
)

(define-read-only (get-total-value-locked)
  (ok (var-get total-value-locked))
)

(define-read-only (get-contract-status)
  (ok {
    paused: (var-get contract-paused),
    total-accounts: (var-get total-accounts),
    total-deposits: (var-get total-deposits-made),
    total-value-locked: (var-get total-value-locked),
    platform-fee: (var-get platform-fee-percentage),
    accumulated-fees: (var-get accumulated-fees)
  })
)

(define-read-only (calculate-daily-savings-needed (account-id uint) (days-remaining uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
      (remaining-amount (if (> (get savings-goal account) (get balance account))
        (- (get savings-goal account) (get balance account))
        u0
      ))
    )
    (ok (if (> days-remaining u0) (/ remaining-amount days-remaining) u0))
  )
)

(define-read-only (get-platform-fee-percentage)
  (ok (var-get platform-fee-percentage))
)

(define-read-only (is-goal-reached (account-id uint))
  (let
    (
      (account (unwrap! (map-get? savings-accounts { account-id: account-id }) err-not-found))
    )
    (ok (>= (get balance account) (get savings-goal account)))
  )
)

