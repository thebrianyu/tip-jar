# Tip Jar: Security Review (Milestone 5)

A self-review of `TipJar.sol` (deployed at `0x7C1ACBfD4a2498a1aDae76aEc9193f6C13E25f28` on Base Sepolia) and the web page at https://tip-jar-beige.vercel.app. This is a learning review, **not** a professional audit. The contract holds only worthless test ETH.

## Summary

| # | Risk | Area | Severity on testnet | Severity if this held real money | Status |
|---|---|---|---|---|---|
| 1 | Reentrancy | Contract | None | Low | ✅ Defended (checks-effects-interactions; balance-based withdraw). Proven by `test_ReentrancyCannotDoublePay` |
| 2 | Lost owner key | Contract + ops | Low | **Critical** | ⚠️ Owner is `immutable`, so the funds would be stuck forever |
| 3 | Stolen owner key | Ops | Low | **Critical** | ⚠️ A thief can withdraw everything, instantly |
| 4 | Owner can't receive ETH | Contract | Low | High | ⚠️ `withdraw()` reverts and funds are stuck. Proven by `test_OwnerThatRejectsEthCannotWithdraw` |
| 5 | Smart-account owner (EIP-7702) | Wallet | Low | High | ⚠️ The owner address now runs MetaMask's delegated code |
| 6 | Front-running / ordering | Contract | None | Very low | ✅ Nothing valuable to front-run |
| 7 | Fake activity (self-tipping) | Product | Low | Medium | ⚠️ Can't be prevented on-chain |
| 8 | Zero-amount withdrawals | Contract | None | Very low | ⚠️ Owner can emit `Withdrawn(0)` events (noise only) |
| 9 | Forced ETH | Contract | None | None | ✅ Harmless. `getBalance()` may exceed the sum of tips |
| 10 | Web page supply chain (CDN) | Web | Low | High | ⚠️ viem loads from jsDelivr with no integrity check |
| 11 | Hosting / account takeover | Web + ops | Low | High | ⚠️ Whoever controls GitHub or Vercel controls the page |
| 12 | Phishing copies of the page | Web | Low | High | ⚠️ Anyone can clone the page with a different contract address |
| 13 | Untrusted RPC data | Web | Low | Medium | ⚠️ The page trusts the public RPC for balances and history |
| 14 | Event search doesn't scale | Web | Low | Medium | ⚠️ About 85 RPC requests on first load, growing over time |
| 15 | Deploy key stored in plain text | Ops | Low | **Critical** | ⚠️ `PRIVATE_KEY` sits unencrypted in `.env` |

---

## Contract risks

### 1. Reentrancy: defended
**The attack:** when a contract sends ETH to another contract, the receiver's code runs *in the middle* of the sender's function. A malicious receiver can call back in (re-enter) before the first call finishes. The 2016 DAO hack drained about $60M this way: the vulnerable contract sent money *before* updating its records, so each re-entry was paid again.

**Why TipJar is safe:**
- `withdraw()` follows **checks-effects-interactions**: check `onlyOwner`, read the amount and emit the event, and only then send ETH, as the last step.
- The amount is the contract's *actual* balance (`address(this).balance`), not a number stored separately. Once the ETH has left, the balance really is 0, so a re-entered call can only "withdraw" 0.
- Only the owner can call `withdraw()`, and the money only goes to the owner, so even a successful re-entry pays the same person.

**Proof:** `test_ReentrancyCannotDoublePay` uses a malicious owner contract that re-enters during payment. The re-entry runs, but the owner receives exactly 1 ETH, not 2.

**An auditor would still suggest:** OpenZeppelin's `ReentrancyGuard` as belt-and-braces, and a `NothingToWithdraw` check (see #8).

### 2. Lost owner key: critical for real money
`owner` is `immutable`, and there is no function to change it. If the owner's key is lost (laptop wiped, `.env` deleted, MetaMask seed lost), **every tip is stuck in the contract forever**. Nobody, including you, can get it out.

**Mitigations for a real deployment:**
- A **two-step `transferOwnership`**: the current owner proposes a new owner, and the new owner must accept. The two steps prevent typos that hand ownership to a dead address.
- Make the owner a **multisig** (for example a Safe), where 2 of 3 keys must approve. Losing one key isn't fatal.
- Keep the owner key in a **hardware wallet**, with a backed-up recovery phrase stored offline.

### 3. Stolen owner key: critical for real money
Whoever has the owner key can drain the jar in one transaction. There's no delay, limit or second approval.

**Mitigations:** a multisig owner, a hardware wallet, withdrawing regularly so the jar never holds much, and for larger amounts a **timelock** (withdrawals announced, say, 48 hours ahead, so a theft can be noticed and stopped).

### 4. An owner that can't receive ETH
If the owner address is a contract with no way to accept ETH, `owner.call{value: amount}("")` fails, `withdraw()` reverts with `TransferFailed`, and the funds can never leave.

**Proof:** `test_OwnerThatRejectsEthCannotWithdraw`.

**Mitigation:** `withdrawTo(address recipient)`, where the owner chooses where the money goes, plus ownership transfer (#2) as an escape hatch.

### 5. The owner is now a smart account (EIP-7702)
During testing, MetaMask upgraded the owner address into a **smart account**: its code is now `0xef0100…`, delegating to MetaMask's contract `0x63c0c19a…`. Two consequences:
- **Good:** withdrawals still work, because the delegated code accepts ETH. And TipJar checks **`msg.sender`**, not `tx.origin` (the outer sender), so it correctly recognised the owner even though MetaMask's relayer submitted the transaction.
- **Risk:** the owner's behaviour now depends on code you didn't write. If the owner ever signs a delegation to a **malicious** contract (a real phishing technique in 2025–2026), that contract fully controls the account and can withdraw from the jar. Risk #4 could also appear if the delegate stopped accepting ETH.

**Lesson:** always check `msg.sender`, never `tx.origin`, and treat "upgrade your account" prompts with the same care as transaction approvals.

### 6. Front-running and transaction ordering: not a real risk here
Front-running means seeing someone's pending transaction and getting yours in first to profit. In TipJar there's nothing to profit from: tips don't depend on each other, there are no prices or prizes, and only the owner can withdraw. On Base, a single sequencer orders transactions and there's no public mempool to watch, which reduces the risk further.

**Worth knowing:** tip messages are **public forever** the moment they're sent. Nothing on-chain is private.

### 7. Fake activity (self-tipping)
The owner, or anyone, can tip from many addresses to make the jar look popular. `tip()` can't tell real people apart from one person with many wallets, and blocking the owner's own address wouldn't help, because a second wallet is free. Recent tips is a record of *transactions*, not proof of *real supporters*.

### 8. Zero-amount withdrawals
`withdraw()` on an empty jar succeeds and emits `Withdrawn(0)`. That's harmless, but it clutters the history and wastes the owner's fee. **Fix:** `if (amount == 0) revert NothingToWithdraw();`.

### 9. Forced ETH: harmless
ETH can be pushed into a contract without calling `tip()`, for example as a block reward or through `selfdestruct` from another contract. TipJar handles this fine: `withdraw()` sends the real balance. The only effect is that `getBalance()` may not equal the sum of `TipReceived` amounts. Never write logic that assumes it does.

---

## Web page risks

### 10. Supply chain: the viem library from a CDN
The page imports viem from `cdn.jsdelivr.net`, pinned to version 2.21.54. Pinning protects against *updates*, but if the CDN were compromised, it could serve altered code. That code could ask wallets to sign a different transaction, for example sending ETH elsewhere. The wallet's confirmation screen is then the last line of defense.

**Fix for real money:** bundle viem into the site (served from your own Vercel deployment) or add Subresource Integrity hashes, so the browser refuses a file that doesn't match.

### 11. Hosting and account takeover
Vercel redeploys from GitHub on every push. Whoever controls your **GitHub** or **Vercel** account can replace the page with a malicious one.

**Fix:** turn on **two-factor authentication** on both, keep Vercel's GitHub access limited to `tip-jar`, and protect the `main` branch.

### 12. Phishing copies
Anyone can copy the page and change `CONTRACT` to their own address. Users can't tell the difference by looks alone.

**Mitigation:** publish the real URL and contract address in one trusted place (the README). Users should check the address in the wallet pop-up matches `0x7C1A…5f28`.

### 13. Trusting the public RPC
The page reads balances and history from `base-sepolia-rpc.publicnode.com`. A malicious or broken RPC could show wrong numbers. It *cannot* forge a signature or move funds; the wallet builds and signs real transactions.

**Mitigation:** for real money, use a reputable paid RPC, or cross-check against a second source.

### 14. The event search doesn't scale
The default RPC allows only 200 blocks per log search, and publicnode allows 50,000. With few tips and withdrawals, the page searches all the way back to the deploy block: about 85 requests today (about 4.3 million blocks), and about 1 more every day (Base makes a block every 2 seconds, or about 43,000 a day).

**Fix for a real product:** an indexer (The Graph, Ponder, or a small backend) that stores events in a database, so the page asks one fast question.

---

## Operational risks

### 15. The deploy key is in plain text
`PRIVATE_KEY` sits unencrypted in `.env`. It never reached git (checked before every commit), but any malware or backup tool that reads files could take it. That's acceptable for a test wallet, but **never for real money**.

**Fix:** use an encrypted keystore (`cast wallet import`, then `forge script --account <name>`) or a hardware wallet (`--ledger`), so the key is never stored as plain text.

---

## What a professional audit would check before mainnet

1. **Scope and spec:** confirm the code does exactly what SPEC.md says, and nothing more. Auditors read the spec first.
2. **Manual line-by-line review** by two or more experienced auditors: access control, reentrancy, ETH transfers, events, error handling.
3. **Automated analysis:** static analyzers (Slither, Aderyn) for known bug patterns.
4. **Testing depth:** coverage report (`forge coverage`), fuzz tests (started here), invariant tests (for example "the jar's balance is never negative" or "only the owner's balance increases on withdraw"), and a fork test against the real network.
5. **Compiler and dependencies:** pinned compiler (✅ 0.8.38) and locked pragma (today it's `^0.8.24`, a floating range; lock to `0.8.38`).
6. **Key management and operations:** who holds the owner key, how it's backed up, a multisig, and an incident plan ("what do we do if the key leaks?").
7. **Upgrade and escape hatches:** ownership transfer, an emergency pause (if appropriate), and what happens if the owner can't receive ETH.
8. **Front end:** dependency integrity, hosting and account security, and the wallet prompts users will actually see.
9. **Verification and transparency:** source verified on the block explorer (✅ done on BaseScan and Sourcify).
10. **Report and fixes:** a written report ranking findings by severity, fixes applied, then a re-review of those fixes.

## If I took this to mainnet, I would first
1. Add two-step `transferOwnership`, a `NothingToWithdraw` check, and possibly `withdrawTo`.
2. Make the owner a multisig, with signers on hardware wallets.
3. Lock the pragma, add invariant tests, and run Slither.
4. Bundle viem (no CDN) and turn on 2FA for GitHub and Vercel.
5. Deploy with an encrypted keystore or hardware wallet, not a plain-text `.env` key.
6. Get an independent audit.
