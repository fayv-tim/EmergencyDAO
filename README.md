# EmergencyDAO

**Version:** 1.0.0  
**Language:** Clarity (Stacks blockchain)

A governance smart contract designed for crisis decision-making. Members submit proposals tagged with one of four urgency levels. Each level maps to a shorter voting window and a lower quorum threshold so that critical decisions can be reached and executed quickly. Votes are time-weighted — the earlier a member votes within the window, the more weight their vote carries, incentivising rapid participation during emergencies.

---

## Table of Contents

- [Overview](#overview)
- [Urgency Levels](#urgency-levels)
- [Voting Mechanics](#voting-mechanics)
- [Quorum Requirements](#quorum-requirements)
- [Proposal Lifecycle](#proposal-lifecycle)
- [Public Functions](#public-functions)
- [Read-Only Functions](#read-only-functions)
- [Error Codes](#error-codes)
- [Constants Reference](#constants-reference)

---

## Overview

EmergencyDAO is built around three core ideas:

1. **Speed scales with urgency.** A `CRITICAL` proposal has a ~2-hour voting window; a `LOW` proposal gets a full day.
2. **Early votes matter more.** Vote weight decreases linearly over the voting window, from 100% at the opening block down to 10% at the closing block.
3. **Lower quorum for higher urgency.** Critical situations require only 25% member participation; low-urgency proposals require 50%.

The contract owner manages membership. Any active member can create proposals and cast votes. Finalisation and execution are permissionless — anyone can trigger them once the appropriate conditions are met.

---

## Urgency Levels

| Constant          | Value | Voting Window | Approx. Duration |
|-------------------|-------|---------------|------------------|
| `URGENCY-LOW`     | `u0`  | 144 blocks    | ~1 day           |
| `URGENCY-MEDIUM`  | `u1`  | 72 blocks     | ~12 hours        |
| `URGENCY-HIGH`    | `u2`  | 36 blocks     | ~6 hours         |
| `URGENCY-CRITICAL`| `u3`  | 12 blocks     | ~2 hours         |

> Stacks produces approximately one block every 10 seconds (~144 blocks per day).

---

## Voting Mechanics

Votes are time-weighted using a linear decay formula:

```
weight = MAX_WEIGHT - (elapsed × (MAX_WEIGHT - MIN_WEIGHT) / period)
```

Where:
- `MAX_WEIGHT` = `10000` (basis points, i.e. 100%) — awarded at the very first block
- `MIN_WEIGHT` = `1000` (10%) — awarded at the very last block
- `elapsed` = blocks since the proposal opened (capped at the period length)

A member who votes at block 1 of a window receives 10× the weight of a member who votes at the final block. You can preview the weight you would receive right now using [`get-current-vote-weight`](#read-only-functions).

---

## Quorum Requirements

Quorum is measured as a percentage of the total active member count. A proposal passes only if **both** conditions are met:

1. Enough members voted to satisfy the quorum threshold.
2. Total YES weight exceeds total NO weight.

| Urgency Level | Quorum Threshold |
|---------------|-----------------|
| LOW           | 50%             |
| MEDIUM        | 40%             |
| HIGH          | 30%             |
| CRITICAL      | 25%             |

---

## Proposal Lifecycle

```
Created → ACTIVE → (voting window closes) → finalize-proposal
                                                    ↓
                                           PASSED or FAILED
                                                    ↓
                                         (if PASSED) execute-proposal
                                                    ↓
                                                EXECUTED

At any point while ACTIVE → cancel-proposal → CANCELLED
```

| Status Code | Constant            | Meaning                              |
|-------------|---------------------|--------------------------------------|
| `u0`        | `STATUS-ACTIVE`     | Voting is open                       |
| `u1`        | `STATUS-PASSED`     | Quorum met, YES weight > NO weight   |
| `u2`        | `STATUS-FAILED`     | Quorum not met or NO weight ≥ YES    |
| `u3`        | `STATUS-EXECUTED`   | Proposal actions have been executed  |
| `u4`        | `STATUS-CANCELLED`  | Cancelled by proposer or owner       |

---

## Public Functions

### Membership Management *(owner only)*

#### `add-member (new-member principal)`
Enrols a new voting member. Fails if the principal is already a member.

#### `remove-member (member principal)`
Deactivates an existing member. Their historical votes are preserved but they can no longer create proposals or vote. Decrements the active member count used for quorum calculations.

---

### Proposal Lifecycle

#### `create-proposal (title string-ascii-100) (description string-ascii-500) (urgency-level uint)`
Submits a new emergency proposal. The caller must be an active member. Returns the new proposal ID on success.

**Parameters:**
- `title` — Non-empty string up to 100 characters.
- `description` — Up to 500 characters describing the action.
- `urgency-level` — One of `u0`, `u1`, `u2`, `u3` (the `URGENCY-*` constants).

#### `vote (proposal-id uint) (vote-for bool)`
Casts a time-weighted vote on an active proposal. Each member may vote only once per proposal. Returns the weight assigned to the vote.

**Parameters:**
- `proposal-id` — ID of the target proposal.
- `vote-for` — `true` for YES, `false` for NO.

#### `finalize-proposal (proposal-id uint)`
Transitions a proposal from `ACTIVE` to `PASSED` or `FAILED` once the voting window has closed. Permissionless — any principal may call this. Returns `true` if the proposal passed.

#### `execute-proposal (proposal-id uint)`
Marks a `PASSED` proposal as `EXECUTED` and records the execution block height. Permissionless. In production, this function would dispatch the on-chain action described by the proposal.

#### `cancel-proposal (proposal-id uint)`
Cancels an `ACTIVE` proposal. May only be called by the original proposer or the contract owner.

---

## Read-Only Functions

| Function | Returns | Description |
|----------|---------|-------------|
| `get-proposal (proposal-id uint)` | `(optional proposal)` | Full proposal record |
| `get-vote (proposal-id uint) (voter principal)` | `(optional vote)` | A member's vote on a proposal |
| `get-member (member principal)` | `(optional member)` | Full member record |
| `is-member (addr principal)` | `bool` | Whether a principal is an active member |
| `get-proposal-count` | `uint` | Total proposals ever created |
| `get-member-count` | `uint` | Current active member count |
| `get-current-vote-weight (proposal-id uint)` | `(optional uint)` | Vote weight you'd receive right now |
| `get-proposal-result (proposal-id uint)` | `(optional result)` | Summarised voting results and status |
| `get-voting-period-for-urgency (urgency uint)` | `uint` | Voting window in blocks for a given urgency |
| `get-quorum-for-urgency (urgency uint)` | `uint` | Quorum threshold (bps) for a given urgency |

---

## Error Codes

| Code  | Constant                  | When it's thrown                                            |
|-------|---------------------------|-------------------------------------------------------------|
| `u100`| `ERR-NOT-AUTHORIZED`      | Caller is not the contract owner (for owner-only actions)   |
| `u101`| `ERR-NOT-MEMBER`          | Caller is not an active member                              |
| `u102`| `ERR-ALREADY-MEMBER`      | Target principal is already a member                        |
| `u103`| `ERR-PROPOSAL-NOT-FOUND`  | Proposal ID does not exist or is not in the expected status |
| `u104`| `ERR-PROPOSAL-EXPIRED`    | Voting window has already closed                            |
| `u105`| `ERR-PROPOSAL-ACTIVE`     | Proposal is still active (e.g. trying to finalise early)    |
| `u106`| `ERR-ALREADY-VOTED`       | Caller has already cast a vote on this proposal             |
| `u107`| `ERR-PROPOSAL-NOT-PASSED` | Trying to execute a proposal that has not passed            |
| `u109`| `ERR-INVALID-URGENCY`     | Supplied urgency value is not one of the four valid levels  |
| `u110`| `ERR-INVALID-TITLE`       | Proposal title is empty                                     |
| `u111`| `ERR-NO-QUORUM`           | Quorum was not reached (used internally)                    |

---

## Constants Reference

```clarity
;; Urgency Levels
URGENCY-LOW      u0
URGENCY-MEDIUM   u1
URGENCY-HIGH     u2
URGENCY-CRITICAL u3

;; Voting Periods (blocks)
VOTING-PERIOD-LOW      u144   ;; ~1 day
VOTING-PERIOD-MEDIUM   u72    ;; ~12 hours
VOTING-PERIOD-HIGH     u36    ;; ~6 hours
VOTING-PERIOD-CRITICAL u12    ;; ~2 hours

;; Vote Weight Bounds (basis points)
MAX-VOTE-WEIGHT  u10000  ;; 100% — first block
MIN-VOTE-WEIGHT  u1000   ;; 10%  — last block

;; Quorum Requirements (basis points of active members)
QUORUM-LOW       u5000   ;; 50%
QUORUM-MEDIUM    u4000   ;; 40%
QUORUM-HIGH      u3000   ;; 30%
QUORUM-CRITICAL  u2500   ;; 25%
```