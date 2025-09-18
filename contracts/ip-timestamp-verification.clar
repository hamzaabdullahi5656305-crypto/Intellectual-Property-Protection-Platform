;; IP Timestamp Verification Contract
;; Create immutable timestamps for intellectual property creation and ownership

;; Constants and Error Codes
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-IP-NOT-FOUND (err u101))
(define-constant ERR-IP-ALREADY-EXISTS (err u102))
(define-constant ERR-INVALID-INPUT (err u103))
(define-constant ERR-TRANSFER-DENIED (err u104))
(define-constant ERR-INSUFFICIENT-BALANCE (err u105))
(define-constant ERR-INVALID-PERCENTAGE (err u106))
(define-constant ERR-METADATA-TOO-LONG (err u107))
(define-constant ERR-TITLE-TOO-LONG (err u108))
(define-constant ERR-DESCRIPTION-TOO-LONG (err u109))

;; Registration fee in microSTX (0.01 STX)
(define-constant REGISTRATION-FEE u10000)

;; Maximum lengths for string fields
(define-constant MAX-TITLE-LENGTH u100)
(define-constant MAX-DESCRIPTION-LENGTH u500)
(define-constant MAX-METADATA-LENGTH u200)

;; Data Variables
(define-data-var total-ips uint u0)
(define-data-var platform-fee-percentage uint u100)
(define-data-var contract-paused bool false)

;; Main IP registry storing comprehensive IP information
(define-map ip-registry
  { ip-id: (string-ascii 64) }
  {
    owner: principal,
    title: (string-utf8 100),
    description: (string-utf8 500),
    metadata-hash: (string-ascii 200),
    creation-timestamp: uint,
    block-height: uint,
    is-active: bool,
    transfer-count: uint,
    last-updated: uint
  }
)

;; Track IP ownership history for audit trails
(define-map ownership-history
  { ip-id: (string-ascii 64), index: uint }
  {
    previous-owner: principal,
    new-owner: principal,
    transfer-timestamp: uint,
    transfer-block: uint,
    transfer-reason: (string-utf8 200)
  }
)

;; Pending transfer requests for secure ownership changes
(define-map pending-transfers
  { ip-id: (string-ascii 64) }
  {
    from-owner: principal,
    to-owner: principal,
    request-timestamp: uint,
    expiry-block: uint,
    transfer-fee: uint
  }
)

;; Access permissions for IP viewing and usage
(define-map access-permissions
  { ip-id: (string-ascii 64), accessor: principal }
  {
    permission-level: uint, ;; 1=view, 2=use, 3=modify
    granted-by: principal,
    granted-at: uint,
    expires-at: uint,
    is-revoked: bool
  }
)

;; User statistics and reputation tracking
(define-map user-stats
  { user: principal }
  {
    total-ips-registered: uint,
    total-transfers-sent: uint,
    total-transfers-received: uint,
    reputation-score: uint,
    join-timestamp: uint,
    last-activity: uint
  }
)

;; Private Helper Functions

;; Validate string length to prevent abuse
(define-private (is-valid-string-length (str (string-utf8 500)) (max-len uint))
  (<= (len str) max-len)
)

;; Validate IP ID format
(define-private (is-valid-ip-id (ip-id (string-ascii 64)))
  (and
    (> (len ip-id) u0)
    (<= (len ip-id) u64)
  )
)

;; Check if user has sufficient balance for registration
(define-private (has-sufficient-balance (user principal) (amount uint))
  (>= (stx-get-balance user) amount)
)

;; Update user statistics
(define-private (update-user-stats (user principal) (stat-type (string-ascii 20)))
  (let (
    (current-stats (default-to 
      { total-ips-registered: u0, total-transfers-sent: u0, total-transfers-received: u0, 
        reputation-score: u100, join-timestamp: stacks-block-height, last-activity: stacks-block-height }
      (map-get? user-stats { user: user })
    ))
  )
    (map-set user-stats { user: user }
      (if (is-eq stat-type "register")
        (merge current-stats { 
          total-ips-registered: (+ (get total-ips-registered current-stats) u1),
          last-activity: stacks-block-height 
        })
        (if (is-eq stat-type "transfer-sent")
          (merge current-stats { 
            total-transfers-sent: (+ (get total-transfers-sent current-stats) u1),
            last-activity: stacks-block-height 
          })
          (merge current-stats { 
            total-transfers-received: (+ (get total-transfers-received current-stats) u1),
            last-activity: stacks-block-height 
          })
        )
      )
    )
  )
)

;; Record ownership change in history
(define-private (record-ownership-change 
  (ip-id (string-ascii 64)) 
  (old-owner principal) 
  (new-owner principal)
  (reason (string-utf8 200))
)
  (let (
    (ip-data (unwrap-panic (map-get? ip-registry { ip-id: ip-id })))
    (transfer-index (get transfer-count ip-data))
  )
    (map-set ownership-history
      { ip-id: ip-id, index: transfer-index }
      {
        previous-owner: old-owner,
        new-owner: new-owner,
        transfer-timestamp: stacks-block-height,
        transfer-block: stacks-block-height,
        transfer-reason: reason
      }
    )
  )
)

;; Public Functions - Core IP Management

;; Register new intellectual property with comprehensive validation
(define-public (register-ip 
  (ip-id (string-ascii 64))
  (title (string-utf8 100))
  (description (string-utf8 500))
  (metadata-hash (string-ascii 200))
)
  (begin
    ;; Validate contract is not paused
    (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
    
    ;; Validate inputs
    (asserts! (is-valid-ip-id ip-id) ERR-INVALID-INPUT)
    (asserts! (is-valid-string-length title MAX-TITLE-LENGTH) ERR-TITLE-TOO-LONG)
    (asserts! (is-valid-string-length description MAX-DESCRIPTION-LENGTH) ERR-DESCRIPTION-TOO-LONG)
    (asserts! (<= (len metadata-hash) MAX-METADATA-LENGTH) ERR-METADATA-TOO-LONG)
    
    ;; Check IP doesn't already exist
    (asserts! (is-none (map-get? ip-registry { ip-id: ip-id })) ERR-IP-ALREADY-EXISTS)
    
    ;; Verify user has sufficient balance for registration fee
    (asserts! (has-sufficient-balance tx-sender REGISTRATION-FEE) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer registration fee to contract
    (try! (stx-transfer? REGISTRATION-FEE tx-sender (as-contract tx-sender)))
    
    ;; Register the IP
    (map-set ip-registry { ip-id: ip-id }
      {
        owner: tx-sender,
        title: title,
        description: description,
        metadata-hash: metadata-hash,
        creation-timestamp: stacks-block-height,
        block-height: stacks-block-height,
        is-active: true,
        transfer-count: u0,
        last-updated: stacks-block-height
      }
    )
    
    ;; Update statistics
    (update-user-stats tx-sender "register")
    (var-set total-ips (+ (var-get total-ips) u1))
    
    (ok ip-id)
  )
)

;; Initiate IP ownership transfer with security checks
(define-public (initiate-transfer 
  (ip-id (string-ascii 64))
  (new-owner principal)
  (expiry-blocks uint)
)
  (let (
    (ip-data (unwrap! (map-get? ip-registry { ip-id: ip-id }) ERR-IP-NOT-FOUND))
  )
    ;; Validate ownership and active status
    (asserts! (is-eq tx-sender (get owner ip-data)) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active ip-data) ERR-TRANSFER-DENIED)
    (asserts! (not (is-eq tx-sender new-owner)) ERR-INVALID-INPUT)
    
    ;; Create pending transfer request
    (map-set pending-transfers { ip-id: ip-id }
      {
        from-owner: tx-sender,
        to-owner: new-owner,
        request-timestamp: stacks-block-height,
        expiry-block: (+ stacks-block-height expiry-blocks),
        transfer-fee: u0
      }
    )
    
    (ok true)
  )
)

;; Accept pending ownership transfer
(define-public (accept-transfer (ip-id (string-ascii 64)))
  (let (
    (pending-transfer (unwrap! (map-get? pending-transfers { ip-id: ip-id }) ERR-IP-NOT-FOUND))
    (ip-data (unwrap! (map-get? ip-registry { ip-id: ip-id }) ERR-IP-NOT-FOUND))
  )
    ;; Validate transfer request
    (asserts! (is-eq tx-sender (get to-owner pending-transfer)) ERR-NOT-AUTHORIZED)
    (asserts! (< stacks-block-height (get expiry-block pending-transfer)) ERR-TRANSFER-DENIED)
    
    ;; Record ownership change
    (record-ownership-change ip-id (get from-owner pending-transfer) tx-sender u"Transfer accepted")
    
    ;; Update IP registry
    (map-set ip-registry { ip-id: ip-id }
      (merge ip-data {
        owner: tx-sender,
        transfer-count: (+ (get transfer-count ip-data) u1),
        last-updated: stacks-block-height
      })
    )
    
    ;; Update user statistics
    (update-user-stats (get from-owner pending-transfer) "transfer-sent")
    (update-user-stats tx-sender "transfer-received")
    
    ;; Clear pending transfer
    (map-delete pending-transfers { ip-id: ip-id })
    
    (ok true)
  )
)

;; Update IP metadata (owner only)
(define-public (update-ip-metadata 
  (ip-id (string-ascii 64))
  (new-title (string-utf8 100))
  (new-description (string-utf8 500))
  (new-metadata-hash (string-ascii 200))
)
  (let (
    (ip-data (unwrap! (map-get? ip-registry { ip-id: ip-id }) ERR-IP-NOT-FOUND))
  )
    ;; Validate ownership and input
    (asserts! (is-eq tx-sender (get owner ip-data)) ERR-NOT-AUTHORIZED)
    (asserts! (is-valid-string-length new-title MAX-TITLE-LENGTH) ERR-TITLE-TOO-LONG)
    (asserts! (is-valid-string-length new-description MAX-DESCRIPTION-LENGTH) ERR-DESCRIPTION-TOO-LONG)
    (asserts! (<= (len new-metadata-hash) MAX-METADATA-LENGTH) ERR-METADATA-TOO-LONG)
    
    ;; Update IP data
    (map-set ip-registry { ip-id: ip-id }
      (merge ip-data {
        title: new-title,
        description: new-description,
        metadata-hash: new-metadata-hash,
        last-updated: stacks-block-height
      })
    )
    
    (ok true)
  )
)

;; Grant access permission to another user
(define-public (grant-access 
  (ip-id (string-ascii 64))
  (accessor principal)
  (permission-level uint)
  (duration-blocks uint)
)
  (let (
    (ip-data (unwrap! (map-get? ip-registry { ip-id: ip-id }) ERR-IP-NOT-FOUND))
  )
    ;; Validate ownership and permission level
    (asserts! (is-eq tx-sender (get owner ip-data)) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= permission-level u1) (<= permission-level u3)) ERR-INVALID-INPUT)
    
    ;; Grant access permission
    (map-set access-permissions { ip-id: ip-id, accessor: accessor }
      {
        permission-level: permission-level,
        granted-by: tx-sender,
        granted-at: stacks-block-height,
        expires-at: (+ stacks-block-height duration-blocks),
        is-revoked: false
      }
    )
    
    (ok true)
  )
)

;; Read-Only Functions

;; Get comprehensive IP information
(define-read-only (get-ip-info (ip-id (string-ascii 64)))
  (map-get? ip-registry { ip-id: ip-id })
)

;; Verify IP ownership
(define-read-only (verify-ownership (ip-id (string-ascii 64)) (claimed-owner principal))
  (match (map-get? ip-registry { ip-id: ip-id })
    ip-data (is-eq (get owner ip-data) claimed-owner)
    false
  )
)

;; Get ownership history for an IP
(define-read-only (get-ownership-history (ip-id (string-ascii 64)) (index uint))
  (map-get? ownership-history { ip-id: ip-id, index: index })
)

;; Check if IP exists and is active
(define-read-only (ip-exists (ip-id (string-ascii 64)))
  (match (map-get? ip-registry { ip-id: ip-id })
    ip-data (get is-active ip-data)
    false
  )
)

;; Get user statistics
(define-read-only (get-user-stats (user principal))
  (map-get? user-stats { user: user })
)

;; Get pending transfer information
(define-read-only (get-pending-transfer (ip-id (string-ascii 64)))
  (map-get? pending-transfers { ip-id: ip-id })
)

;; Check access permissions
(define-read-only (check-access (ip-id (string-ascii 64)) (accessor principal))
  (match (map-get? access-permissions { ip-id: ip-id, accessor: accessor })
    permission-data 
      (and 
        (not (get is-revoked permission-data))
        (< stacks-block-height (get expires-at permission-data))
      )
    false
  )
)

;; Get total registered IPs
(define-read-only (get-total-ips)
  (var-get total-ips)
)

;; Get registration fee
(define-read-only (get-registration-fee)
  REGISTRATION-FEE
)

;; Check if contract is paused
(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

;; Admin Functions (Contract Owner Only)

;; Emergency pause contract
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Resume contract operations
(define-public (resume-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Update platform fee percentage
(define-public (update-platform-fee (new-fee-percentage uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-fee-percentage u1000) ERR-INVALID-PERCENTAGE) ;; Max 10%
    (var-set platform-fee-percentage new-fee-percentage)
    (ok true)
  )
)

