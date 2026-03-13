# StakeVoice

**Version:** 1.0.0

StakeVoice is a decentralized registry for investor voting rights, proxy delegation, and beneficial-owner verification on the Stacks blockchain. It allows investors to register as beneficial owners of stake-based voting rights, delegate their votes via proxy, cast votes on proposals, and verify ownership on-chain. An admin can create proposals and manage the registry while investors retain sovereign control of their stake.

---

## Table of Contents

- [Features](#features)
- [Architecture Overview](#architecture-overview)
- [Error Codes](#error-codes)
- [Contract Functions](#contract-functions)
  - [Investor Registration](#investor-registration)
  - [Proxy Delegation](#proxy-delegation)
  - [Proposals and Voting](#proposals-and-voting)
  - [Beneficial Owner Verification](#beneficial-owner-verification)
  - [Admin](#admin)
  - [Read-Only Functions](#read-only-functions)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Features

- **Investor Registration** -- Investors self-register with a declared stake amount. Registrations can be updated or soft-deactivated while preserving on-chain history.
- **Proxy Delegation** -- Any registered investor can delegate their voting power to another registered investor. Circular delegation is detected and prevented. Delegations must be explicitly revoked before re-assigning.
- **Proposal Lifecycle** -- An admin creates proposals with a title and block-height-based duration. Proposals are active until closed by the admin or until they expire.
- **Stake-Weighted Voting** -- Votes are weighted by effective voting power (own stake plus any delegated power). Each investor may vote once per proposal.
- **Beneficial-Owner Verification** -- The admin can attest or revoke a registered investor's beneficial-owner status, providing an on-chain verification record.
- **Admin Management** -- The contract deployer is the initial admin. Admin privileges can be transferred to another principal.

---

## Architecture Overview

StakeVoice uses five core data maps:

| Map | Key | Purpose |
|---|---|---|
| `investors` | `principal` | Stores stake amount, registration block height, and active flag |
| `delegations` | `principal` (delegator) | Maps a delegator to their chosen delegate |
| `delegated-power` | `principal` (delegate) | Tracks accumulated voting power received via delegation |
| `proposals` | `uint` (proposal-id) | Stores proposal metadata, status, and vote tallies |
| `votes` | `{ proposal-id, voter }` | Records individual votes with power and direction |
| `verified-owners` | `principal` | Tracks admin-attested beneficial-owner verification |

Three data variables maintain global state:

- `admin` -- the current admin principal
- `proposal-counter` -- auto-incrementing proposal ID
- `total-registered-stake` -- aggregate stake across all registered investors

---

## Error Codes

| Code | Constant | Description |
|------|----------|-------------|
| u1000 | `ERR_UNAUTHORIZED` | Caller is not the contract admin |
| u1001 | `ERR_ALREADY_REGISTERED` | Investor is already registered |
| u1002 | `ERR_NOT_REGISTERED` | Investor is not registered |
| u1003 | `ERR_INVALID_STAKE` | Stake amount must be greater than zero |
| u1004 | `ERR_SELF_DELEGATION` | Cannot delegate voting power to yourself |
| u1005 | `ERR_DELEGATE_NOT_REGISTERED` | Delegation target is not a registered investor |
| u1006 | `ERR_PROPOSAL_NOT_FOUND` | No proposal exists with the given ID |
| u1007 | `ERR_PROPOSAL_NOT_ACTIVE` | Proposal is not in active status |
| u1008 | `ERR_ALREADY_VOTED` | Voter has already cast a vote on this proposal |
| u1009 | `ERR_PROPOSAL_EXPIRED` | Current block height exceeds the proposal end height |
| u1010 | `ERR_NO_VOTING_POWER` | Voter has zero effective voting power |
| u1011 | `ERR_INVALID_TITLE` | Proposal title must not be empty |
| u1012 | `ERR_DELEGATION_EXISTS` | An active delegation already exists; revoke it first |
| u1013 | `ERR_NO_DELEGATION` | No active delegation exists to revoke |
| u1014 | `ERR_INVALID_PROPOSAL_ID` | The proposal ID is invalid |
| u1015 | `ERR_CIRCULAR_DELEGATION` | Delegation would create a circular loop |

---

## Contract Functions

### Investor Registration

#### `register-investor`

```
(define-public (register-investor (stake uint)) -> (response bool uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `stake` | `uint` | The amount of stake the investor is registering with. Must be greater than zero. |

Registers the caller as a new investor. Records the stake amount and the current block height. Fails if the caller is already registered or if the stake is zero. Increments the global `total-registered-stake`.

#### `update-stake`

```
(define-public (update-stake (new-stake uint)) -> (response bool uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `new-stake` | `uint` | The new stake amount. Must be greater than zero. |

Updates the caller's registered stake. Adjusts the global total stake and, if the caller has an active delegation, recalculates the delegate's received power accordingly.

#### `deactivate-investor`

```
(define-public (deactivate-investor) -> (response bool uint))
```

No parameters. Soft-deactivates the caller's investor registration by setting `active` to `false`. The investor record is preserved for historical reference. Subtracts the investor's stake from the global total.

---

### Proxy Delegation

#### `delegate-vote`

```
(define-public (delegate-vote (delegate principal)) -> (response bool uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `delegate` | `principal` | The registered investor who will receive the caller's voting power. |

Delegates the caller's entire stake as voting power to another registered investor. The caller retains their registration but loses their own voting power for the duration of the delegation. Guards against self-delegation, unregistered delegates, overwriting existing delegations, and simple circular delegation (A delegates to B, then B attempts to delegate to A).

#### `revoke-delegation`

```
(define-public (revoke-delegation) -> (response bool uint))
```

No parameters. Revokes the caller's existing delegation, returning their voting power to themselves and subtracting it from the delegate's accumulated power.

---

### Proposals and Voting

#### `create-proposal`

```
(define-public (create-proposal (title (string-ascii 80)) (duration uint)) -> (response uint uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `title` | `(string-ascii 80)` | A short title for the proposal. Must not be empty. |
| `duration` | `uint` | Number of blocks the proposal remains open for voting, relative to the current block height. |

**Admin-only.** Creates a new proposal with status `ACTIVE`. Returns the new proposal ID on success. The proposal expires at `stacks-block-height + duration`.

#### `cast-vote`

```
(define-public (cast-vote (proposal-id uint) (in-favor bool)) -> (response bool uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `proposal-id` | `uint` | The ID of the proposal to vote on. |
| `in-favor` | `bool` | `true` to vote for the proposal, `false` to vote against. |

Casts a stake-weighted vote on an active, non-expired proposal. The voter must be a registered investor with positive effective voting power and must not have already voted on this proposal. Updates the proposal's `votes-for` or `votes-against` tally and records the individual vote.

#### `close-proposal`

```
(define-public (close-proposal (proposal-id uint)) -> (response bool uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `proposal-id` | `uint` | The ID of the proposal to close. |

**Admin-only.** Sets the proposal status to `CLOSED`, preventing further votes regardless of the end height.

---

### Beneficial Owner Verification

#### `verify-owner`

```
(define-public (verify-owner (owner principal)) -> (response bool uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `owner` | `principal` | The registered investor to verify as a beneficial owner. |

**Admin-only.** Attests that the specified principal is a verified beneficial owner. The investor must be registered.

#### `revoke-verification`

```
(define-public (revoke-verification (owner principal)) -> (response bool uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `owner` | `principal` | The principal whose verification status is being revoked. |

**Admin-only.** Revokes beneficial-owner verification for the specified principal.

---

### Admin

#### `set-admin`

```
(define-public (set-admin (new-admin principal)) -> (response bool uint))
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `new-admin` | `principal` | The principal to transfer admin privileges to. |

**Admin-only.** Transfers the admin role to a new principal. The previous admin immediately loses all admin privileges.

---

### Read-Only Functions

| Function | Parameters | Returns | Description |
|----------|------------|---------|-------------|
| `get-investor` | `(who principal)` | `(optional {stake, registered-at, active})` | Returns full investor record or `none`. |
| `is-registered` | `(who principal)` | `bool` | Returns `true` if the principal is registered and active. |
| `get-delegate` | `(who principal)` | `(optional principal)` | Returns the delegate for the investor, or `none`. |
| `get-voting-power` | `(who principal)` | `uint` | Returns effective voting power (own stake + delegated power, minus own stake if delegated away). |
| `get-proposal` | `(proposal-id uint)` | `(optional {title, creator, status, created-at, end-height, votes-for, votes-against, total-vote-power})` | Returns full proposal record or `none`. |
| `get-proposal-count` | none | `uint` | Returns the total number of proposals created. |
| `get-vote` | `(proposal-id uint) (voter principal)` | `(optional {vote-power, in-favor})` | Returns a voter's recorded vote on a proposal, or `none`. |
| `is-verified-owner` | `(who principal)` | `bool` | Returns `true` if the principal has active beneficial-owner verification. |
| `get-verification` | `(who principal)` | `(optional {verified, verified-at})` | Returns the full verification record or `none`. |
| `get-total-stake` | none | `uint` | Returns the aggregate registered stake across all investors. |
| `get-admin` | none | `principal` | Returns the current admin principal. |
| `proposal-passed` | `(proposal-id uint)` | `(response bool uint)` | Returns `true` if votes-for exceeds votes-against. Returns an error if the proposal does not exist. |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) (v2.0 or later)
- [Stacks CLI](https://docs.stacks.co/references/stacks-cli) (for mainnet/testnet deployment)

### Project Setup

1. Create a new Clarinet project:

```bash
clarinet new stakevoice
cd stakevoice
```

2. Place the contract source file at `contracts/stakevoice.clar`. If a default contract was generated, replace it with the StakeVoice contract code.

3. Ensure the contract is registered in `Clarinet.toml`:

```toml
[contracts.stakevoice]
path = "contracts/stakevoice.clar"
clarity_version = 2
epoch = 2.5
```

4. Validate the contract syntax:

```bash
clarinet check
```

---

## Testing

### Console Testing

Launch the Clarinet console for interactive testing:

```bash
clarinet console
```

Example session:

```clarity
;; Register an investor with 500 stake
(contract-call? .stakevoice register-investor u500)
;; => (ok true)

;; Create a proposal (as deployer/admin)
(contract-call? .stakevoice create-proposal "Increase treasury allocation" u1000)
;; => (ok u1)

;; Vote in favor
(contract-call? .stakevoice cast-vote u1 true)
;; => (ok true)

;; Check proposal result
(contract-call? .stakevoice proposal-passed u1)
;; => (ok true)

;; Verify voting power
(contract-call? .stakevoice get-voting-power tx-sender)
;; => u500
```

### Unit Tests

Create test files in the `tests/` directory. Clarinet supports TypeScript-based tests using the Clarinet SDK:

```bash
npm install @hirosystems/clarinet-sdk vitest
```

Run the test suite:

```bash
vitest run
```

---

## Deployment

### Testnet Deployment

1. Configure your deployment plan in `settings/Devnet.toml` or generate a deployment plan:

```bash
clarinet deployments generate --testnet
```

2. Review the generated deployment plan in `deployments/default.testnet-plan.yaml`.

3. Apply the deployment:

```bash
clarinet deployments apply --testnet
```

### Mainnet Deployment

1. Generate the mainnet deployment plan:

```bash
clarinet deployments generate --mainnet
```

2. Review the deployment plan carefully. Verify the deployer address and any cost estimations.

3. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

Ensure your deployer wallet has sufficient STX to cover transaction fees before deploying.

---

## Security Considerations

- **Admin Centralization** -- The admin role has significant power (proposal creation, owner verification, proposal closing). Consider implementing a multi-sig or DAO-based admin transition for production use.
- **Stake Declaration** -- Stake values are self-declared and not tied to on-chain token balances. Integrators should consider wrapping or extending this contract to bind stake to actual token holdings.
- **Delegation Depth** -- Circular delegation detection covers only direct loops (A to B to A). Multi-hop circular delegations (A to B to C to A) are not detected. Delegated power does not chain transitively.
- **Proposal Expiration** -- Proposals expire based on Stacks block height. Block production timing is variable and should be accounted for when setting duration values.
- **Soft Deletion** -- Deactivated investors retain their map entries. The deactivation does not automatically revoke delegations or votes already cast.

---

## License

This project is unlicensed. Specify an appropriate open-source license before distributing.