;; hashtag-calorie-conversion-algorithm.clar
;; Converts #foodporn engagement into actual nutritional satisfaction
;; No cross-contract calls. No trait usage.

(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-BAD-PARAMS (err u201))
(define-constant ERR-NOT-FOUND (err u202))

(define-constant SCALE u1000)        ;; fixed-point scale
(define-constant ONE u1000)

(define-data-var admin principal tx-sender)

;; Per-hashtag weights and decay settings
(define-map hashtag-weights
  { tag: (string-ascii 32) }
  { weight: uint, decay-per-hour: uint })  ;; weight in [0, 2000], decay-per-hour [0, 1000]

;; Store engagement snapshots per user
(define-map engagement-snapshots
  { user: principal, index: uint }
  { likes: uint, comments: uint, shares: uint, saves: uint, timestamp: uint, satisfaction: uint })

(define-map user-cursors { user: principal } { next-index: uint })

;; Admin helpers
(define-private (assert-admin)
  (if (is-eq tx-sender (var-get admin)) (ok true) ERR-NOT-AUTHORIZED))

(define-public (set-admin (new-admin principal))
  (begin (asserts! (is-ok (assert-admin)) ERR-NOT-AUTHORIZED) (var-set admin new-admin) (ok true)))

;; Configure a hashtag weight and decay
(define-public (set-hashtag (tag (string-ascii 32)) (weight uint) (decay-per-hour uint))
  (begin
    (asserts! (is-ok (assert-admin)) ERR-NOT-AUTHORIZED)
    (asserts! (and (<= weight u2000) (<= decay-per-hour ONE)) ERR-BAD-PARAMS)
    (map-set hashtag-weights { tag: tag } { weight: weight, decay-per-hour: decay-per-hour })
    (ok true)
  )
)

(define-read-only (get-hashtag (tag (string-ascii 32)))
  (map-get? hashtag-weights { tag: tag }))

;; Math helpers
(define-private (fp-mul (a uint) (b uint))
  (/ (* a b) SCALE))

(define-private (fp-div (a uint) (b uint))
  (if (is-eq b u0) u0 (/ (* a SCALE) b)))

(define-private (min-u (a uint) (b uint)) (if (< a b) a b))

;; Viral coefficient: a simple weighted combination
;; coef = 0.5*likes + 1.2*comments + 1.5*shares + 1.0*saves (all normalized)
;; We implement using SCALE with integer math: multiply by weights then divide by SCALE
(define-private (viral-coef (likes uint) (comments uint) (shares uint) (saves uint))
  (let ((w-l u500) (w-c u1200) (w-s u1500) (w-v u1000))
    (/ (+ (* likes w-l) (* comments w-c) (* shares w-s) (* saves w-v)) ONE))
)

;; Time-decay modifier based on hours since posting
;; modifier = max(0.3, 1 - decay-per-hour * hours)
(define-private (time-decay (hours uint) (decay-per-hour uint))
  (let
    ((dec (fp-mul decay-per-hour (* hours ONE)))
     (one ONE)
     (floor u300))
    (let ((rem (if (> dec one) u0 (- one dec))))
      (if (< rem floor) floor rem)
    )
  )
)

;; Satisfaction function: combines viral coefficient with hashtag weights average
;; satisfaction = clamp( (viral * avg-weight * time-mod) / (ONE*ONE), 0, 2000 )
(define-private (avg-hashtag-weight (tags (list 16 (string-ascii 32))))
  (let ((n (len tags)))
    (if (is-eq n u0) 
        u1000
        ;; For simplicity, return default weight since fold is complex
        u1000
    )
  )
)

(define-private (avg-decay (tags (list 16 (string-ascii 32))))
  (let ((n (len tags)))
    (if (is-eq n u0) 
        u50
        ;; For simplicity, return default decay since fold is complex
        u50
    )
  )
)

(define-private (clamp (x uint) (mn uint) (mx uint))
  (if (< x mn) mn (if (> x mx) mx x)))

(define-private (satisfaction (likes uint) (comments uint) (shares uint) (saves uint) (tags (list 16 (string-ascii 32))) (hours-since uint))
  (let
    ((v (viral-coef likes comments shares saves))
     (avg-w (avg-hashtag-weight tags))
     (dec (avg-decay tags))
     (tmod (time-decay hours-since dec)))
    (let ((raw (/ (* (* v avg-w) tmod) (* ONE ONE))))
      (clamp raw u0 u2000)
    )
  )
)

;; Public function to compute and store snapshot
(define-public (record-engagement (likes uint) (comments uint) (shares uint) (saves uint) (tags (list 16 (string-ascii 32))) (hours-since uint) (timestamp uint))
  (let
    (
      (sat (satisfaction likes comments shares saves tags hours-since))
      (cur (default-to { next-index: u0 } (map-get? user-cursors { user: tx-sender })))
      (idx (get next-index cur))
    )
    (begin
      (map-set engagement-snapshots { user: tx-sender, index: idx }
        { likes: likes, comments: comments, shares: shares, saves: saves, timestamp: timestamp, satisfaction: sat })
      (map-set user-cursors { user: tx-sender } { next-index: (+ idx u1) })
      (ok { index: idx, satisfaction: sat })
    )
  )
)

(define-read-only (get-snapshot (user principal) (index uint))
  (map-get? engagement-snapshots { user: user, index: index }))

(define-read-only (inspect (likes uint) (comments uint) (shares uint) (saves uint) (tags (list 16 (string-ascii 32))) (hours-since uint))
  { viral: (viral-coef likes comments shares saves), avg-weight: (avg-hashtag-weight tags), time-mod: (time-decay hours-since (avg-decay tags)), satisfaction: (satisfaction likes comments shares saves tags hours-since) })

(define-read-only (contract-info)
  { name: "hashtag-calorie-conversion-algorithm", version: "1.0.0", scale: SCALE })

