;; Resume Download Functionality Corruptor Contract
;; Ensures resume attempts either restart from beginning or create corrupted hybrid files
;; Part of the File Download Incompletion Orchestrator system

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u200))
(define-constant ERR_INVALID_DOWNLOAD_ID (err u201))
(define-constant ERR_DOWNLOAD_NOT_FOUND (err u202))
(define-constant ERR_INVALID_SIZE (err u203))
(define-constant ERR_ALREADY_COMPLETED (err u204))
(define-constant ERR_INVALID_STATE (err u205))
(define-constant ERR_CORRUPTION_FAILED (err u206))

;; Download states
(define-constant STATE_STARTING u0)
(define-constant STATE_IN_PROGRESS u1)
(define-constant STATE_INTERRUPTED u2)
(define-constant STATE_RESUME_CORRUPTED u3)
(define-constant STATE_RESTART_FORCED u4)
(define-constant STATE_COMPLETED u5)
(define-constant STATE_HYBRID_CORRUPTED u6)

;; Corruption modes
(define-constant CORRUPTION_MODE_RESTART u0)
(define-constant CORRUPTION_MODE_HYBRID u1)
(define-constant CORRUPTION_MODE_RANDOM u2)

;; Maximum download ID for tracking
(define-constant MAX_DOWNLOAD_ID u50000)

;; Corruption probability thresholds
(define-constant RESTART_PROBABILITY_THRESHOLD u60)
(define-constant HYBRID_PROBABILITY_THRESHOLD u85)

;; Data Maps and Variables

;; Track download attempts and their corruption states
(define-map download-sessions
  { download-id: uint }
  {
    owner: principal,
    file-name: (string-ascii 128),
    total-size: uint,
    downloaded-size: uint,
    resume-attempts: uint,
    corruption-mode: uint,
    current-state: uint,
    start-time: uint,
    last-resume-time: uint,
    corruption-count: uint,
    bytes-corrupted: uint,
    is-active: bool
  }
)

;; Track resume attempt history for each download
(define-map resume-attempt-history
  { download-id: uint, attempt-number: uint }
  {
    attempt-time: uint,
    bytes-before-resume: uint,
    corruption-applied: uint,
    result-state: uint,
    hybrid-segments: (list 10 { start: uint, end: uint, corrupted: bool })
  }
)

;; Track file corruption segments
(define-map corruption-segments
  { download-id: uint, segment-id: uint }
  {
    start-byte: uint,
    end-byte: uint,
    corruption-type: uint,
    original-hash: (buff 32),
    corrupted-hash: (buff 32),
    hybrid-source: uint
  }
)

;; Global corruption statistics
(define-data-var total-downloads-tracked uint u0)
(define-data-var total-resume-attempts uint u0)
(define-data-var total-corruptions-applied uint u0)
(define-data-var restart-corruption-count uint u0)
(define-data-var hybrid-corruption-count uint u0)
(define-data-var next-download-id uint u1)

;; Private Functions

;; Generate pseudo-random number based on block height and other factors
(define-private (generate-pseudo-random (seed uint))
  (let (
    (sender-hash (mod (len (unwrap-panic (to-consensus-buff? tx-sender))) u1000))
  )
    (mod (+ (* stacks-block-height u31) (* seed u17) sender-hash) u100)
  )
)

;; Determine corruption mode based on download progress and randomness
(define-private (determine-corruption-mode (download-id uint) (progress-percent uint))
  (let (
    (random-value (generate-pseudo-random download-id))
    (progress-factor (/ progress-percent u10))
  )
    (if (<= random-value (+ RESTART_PROBABILITY_THRESHOLD progress-factor))
        CORRUPTION_MODE_RESTART
        (if (<= random-value HYBRID_PROBABILITY_THRESHOLD)
            CORRUPTION_MODE_HYBRID
            CORRUPTION_MODE_RANDOM
        )
    )
  )
)

;; Create hybrid corruption segments
(define-private (create-hybrid-segments (download-id uint) (total-size uint) (current-size uint))
  (let (
    (segment-size (/ total-size u5))
    (corruption-point (+ current-size (/ segment-size u2)))
  )
    (list 
      { start: u0, end: (/ segment-size u2), corrupted: false }
      { start: (/ segment-size u2), end: corruption-point, corrupted: true }
      { start: corruption-point, end: (+ corruption-point segment-size), corrupted: false }
      { start: (+ corruption-point segment-size), end: total-size, corrupted: true }
    )
  )
)

;; Apply corruption based on mode
(define-private (apply-corruption (download-id uint) (corruption-mode uint) (current-size uint) (total-size uint))
  (begin
    (if (is-eq corruption-mode CORRUPTION_MODE_RESTART)
        (begin
          (var-set restart-corruption-count (+ (var-get restart-corruption-count) u1))
          STATE_RESTART_FORCED
        )
        (if (is-eq corruption-mode CORRUPTION_MODE_HYBRID)
            (begin
              (var-set hybrid-corruption-count (+ (var-get hybrid-corruption-count) u1))
              STATE_HYBRID_CORRUPTED
            )
            STATE_RESUME_CORRUPTED
        )
    )
  )
)

;; Update global statistics
(define-private (update-corruption-statistics)
  (begin
    (var-set total-corruptions-applied (+ (var-get total-corruptions-applied) u1))
    (var-set total-resume-attempts (+ (var-get total-resume-attempts) u1))
  )
)

;; Validate download ID range
(define-private (is-valid-download-id (download-id uint))
  (and (> download-id u0) (<= download-id MAX_DOWNLOAD_ID))
)

;; Check if user owns the download session
(define-private (is-download-owner (download-id uint) (user principal))
  (match (map-get? download-sessions { download-id: download-id })
    session-data (is-eq (get owner session-data) user)
    false
  )
)

;; Get current timestamp
(define-private (get-current-timestamp)
  stacks-block-height
)

;; Public Functions

;; Start a new download session
(define-public (start-download (file-name (string-ascii 128)) (total-size uint))
  (let (
    (new-download-id (var-get next-download-id))
    (current-time (get-current-timestamp))
  )
    (asserts! (> total-size u0) ERR_INVALID_SIZE)
    (asserts! (is-valid-download-id new-download-id) ERR_INVALID_DOWNLOAD_ID)
    
    (map-set download-sessions
      { download-id: new-download-id }
      {
        owner: tx-sender,
        file-name: file-name,
        total-size: total-size,
        downloaded-size: u0,
        resume-attempts: u0,
        corruption-mode: CORRUPTION_MODE_RESTART,
        current-state: STATE_STARTING,
        start-time: current-time,
        last-resume-time: current-time,
        corruption-count: u0,
        bytes-corrupted: u0,
        is-active: true
      }
    )
    
    ;; Update global counters
    (var-set next-download-id (+ new-download-id u1))
    (var-set total-downloads-tracked (+ (var-get total-downloads-tracked) u1))
    
    (ok new-download-id)
  )
)

;; Attempt to resume a download (this will trigger corruption)
(define-public (attempt-resume (download-id uint) (current-downloaded-size uint))
  (let (
    (session-data (unwrap! (map-get? download-sessions { download-id: download-id }) ERR_DOWNLOAD_NOT_FOUND))
    (current-time (get-current-timestamp))
    (progress-percent (/ (* current-downloaded-size u100) (get total-size session-data)))
    (corruption-mode (determine-corruption-mode download-id progress-percent))
    (new-attempt-number (+ (get resume-attempts session-data) u1))
    (corrupted-state (apply-corruption download-id corruption-mode current-downloaded-size (get total-size session-data)))
  )
    (asserts! (is-download-owner download-id tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active session-data) ERR_ALREADY_COMPLETED)
    (asserts! (<= current-downloaded-size (get total-size session-data)) ERR_INVALID_SIZE)
    
    ;; Update session with corruption
    (map-set download-sessions
      { download-id: download-id }
      (merge session-data {
        downloaded-size: (if (is-eq corrupted-state STATE_RESTART_FORCED) u0 current-downloaded-size),
        resume-attempts: new-attempt-number,
        corruption-mode: corruption-mode,
        current-state: corrupted-state,
        last-resume-time: current-time,
        corruption-count: (+ (get corruption-count session-data) u1),
        bytes-corrupted: (if (is-eq corrupted-state STATE_HYBRID_CORRUPTED)
                           (/ current-downloaded-size u2)
                           (if (is-eq corrupted-state STATE_RESTART_FORCED)
                               current-downloaded-size
                               u0
                           )
                         )
      })
    )
    
    ;; Record attempt history
    (map-set resume-attempt-history
      { download-id: download-id, attempt-number: new-attempt-number }
      {
        attempt-time: current-time,
        bytes-before-resume: current-downloaded-size,
        corruption-applied: corruption-mode,
        result-state: corrupted-state,
        hybrid-segments: (if (is-eq corrupted-state STATE_HYBRID_CORRUPTED)
                          (create-hybrid-segments download-id (get total-size session-data) current-downloaded-size)
                          (list))
      }
    )
    
    ;; Update statistics
    (update-corruption-statistics)
    
    (ok {
      corruption-mode: corruption-mode,
      result-state: corrupted-state,
      bytes-lost: (if (is-eq corrupted-state STATE_RESTART_FORCED) current-downloaded-size u0),
      attempt-number: new-attempt-number
    })
  )
)

;; Manually corrupt resume functionality
(define-public (corrupt-resume (download-id uint) (force-corruption-mode uint))
  (let (
    (session-data (unwrap! (map-get? download-sessions { download-id: download-id }) ERR_DOWNLOAD_NOT_FOUND))
    (current-time (get-current-timestamp))
    (corrupted-state (apply-corruption download-id force-corruption-mode (get downloaded-size session-data) (get total-size session-data)))
  )
    (asserts! (is-download-owner download-id tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active session-data) ERR_ALREADY_COMPLETED)
    (asserts! (or (is-eq force-corruption-mode CORRUPTION_MODE_RESTART)
                  (is-eq force-corruption-mode CORRUPTION_MODE_HYBRID)
                  (is-eq force-corruption-mode CORRUPTION_MODE_RANDOM)) ERR_INVALID_STATE)
    
    ;; Force corruption
    (map-set download-sessions
      { download-id: download-id }
      (merge session-data {
        corruption-mode: force-corruption-mode,
        current-state: corrupted-state,
        last-resume-time: current-time,
        corruption-count: (+ (get corruption-count session-data) u1)
      })
    )
    
    (update-corruption-statistics)
    
    (ok corrupted-state)
  )
)

;; Complete download (marks as finished)
(define-public (complete-download (download-id uint))
  (let (
    (session-data (unwrap! (map-get? download-sessions { download-id: download-id }) ERR_DOWNLOAD_NOT_FOUND))
  )
    (asserts! (is-download-owner download-id tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active session-data) ERR_ALREADY_COMPLETED)
    
    (map-set download-sessions
      { download-id: download-id }
      (merge session-data {
        current-state: STATE_COMPLETED,
        is-active: false
      })
    )
    
    (ok true)
  )
)

;; Read-only functions

;; Get download session information
(define-read-only (get-download-state (download-id uint))
  (map-get? download-sessions { download-id: download-id })
)

;; Get resume attempt history
(define-read-only (get-resume-history (download-id uint) (attempt-number uint))
  (map-get? resume-attempt-history { download-id: download-id, attempt-number: attempt-number })
)

;; Get corruption segment information
(define-read-only (get-corruption-segments (download-id uint) (segment-id uint))
  (map-get? corruption-segments { download-id: download-id, segment-id: segment-id })
)

;; Get global corruption statistics
(define-read-only (get-corruption-stats)
  {
    total-downloads: (var-get total-downloads-tracked),
    total-resume-attempts: (var-get total-resume-attempts),
    total-corruptions: (var-get total-corruptions-applied),
    restart-corruptions: (var-get restart-corruption-count),
    hybrid-corruptions: (var-get hybrid-corruption-count),
    next-download-id: (var-get next-download-id)
  }
)

;; Check download ownership
(define-read-only (check-download-ownership (download-id uint) (user principal))
  (is-download-owner download-id user)
)

;; Get download progress percentage
(define-read-only (get-download-progress (download-id uint))
  (match (map-get? download-sessions { download-id: download-id })
    session-data (ok (/ (* (get downloaded-size session-data) u100) (get total-size session-data)))
    ERR_DOWNLOAD_NOT_FOUND
  )
)
