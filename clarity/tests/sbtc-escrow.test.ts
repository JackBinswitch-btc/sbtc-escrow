import { describe, expect, it, beforeEach } from "vitest";
import { Cl } from "@stacks/transactions";

const accounts = simnet.getAccounts();
const deployer = accounts.get("deployer")!;
const alice = accounts.get("wallet_1")!;
const bob = accounts.get("wallet_2")!;

const SBTC_AMOUNT = 1_000_000; // 1 sBTC (8 decimals)
const DEADLINE_BLOCKS = 100;

describe("sBTC Escrow Contract", () => {
  beforeEach(() => {
    // Mint sBTC to Alice for testing
    simnet.callPublicFn(
      "mock-sbtc",
      "mint",
      [Cl.uint(SBTC_AMOUNT * 10), Cl.principal(alice)],
      deployer
    );
  });

  describe("create-escrow", () => {
    it("allows user to create escrow with sBTC", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(DEADLINE_BLOCKS),

        ],
        alice
      );

      expect(result).toBeOk(Cl.uint(0)); // First escrow ID is 0

      // Verify escrow was created
      const escrow = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "get-escrow",
        [Cl.uint(0)],
        alice
      );

      expect(escrow.result).toBeSome(
        Cl.tuple({
          initiator: Cl.principal(alice),
          counterparty: Cl.principal(bob),
          "sbtc-amount": Cl.uint(SBTC_AMOUNT),
          deadline: Cl.uint(simnet.blockHeight + DEADLINE_BLOCKS),
          status: Cl.uint(0), // STATUS_PENDING
          "created-at": Cl.uint(simnet.blockHeight),
        })
      );
    });

    it("transfers sBTC from initiator to contract", () => {
      const balanceBefore = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(alice)],
        alice
      );

      simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(DEADLINE_BLOCKS),

        ],
        alice
      );

      const balanceAfter = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(alice)],
        alice
      );

      // Alice's balance should decrease by SBTC_AMOUNT
      const beforeAmount = balanceBefore.result as any;
      const afterAmount = balanceAfter.result as any;

      expect(Number(afterAmount.value)).toBe(
        Number(beforeAmount.value) - SBTC_AMOUNT
      );
    });

    it("rejects create-escrow when deadline-blocks is less than 10", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(9), // below minimum of 10
        ],
        alice
      );

      expect(result).toBeErr(Cl.uint(108)); // ERR_INVALID_DEADLINE
    });

    it("rejects create-escrow when deadline-blocks is zero", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(0), // zero deadline
        ],
        alice
      );

      expect(result).toBeErr(Cl.uint(108)); // ERR_INVALID_DEADLINE
    });

    it("rejects create-escrow when sbtc-amount is zero", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(0), // zero amount
          Cl.uint(DEADLINE_BLOCKS),
        ],
        alice
      );

      expect(result).toBeErr(Cl.uint(109)); // ERR_INVALID_AMOUNT
    });

    it("accepts create-escrow when deadline-blocks equals 10 (minimum)", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(10), // exactly at minimum
        ],
        alice
      );

      expect(result).toBeOk(Cl.uint(0)); // Should succeed
    });

    it("increments escrow ID for each new escrow", () => {
      const { result: id1 } = simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(DEADLINE_BLOCKS),

        ],
        alice
      );

      const { result: id2 } = simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(DEADLINE_BLOCKS),

        ],
        alice
      );

      expect(id1).toBeOk(Cl.uint(0));
      expect(id2).toBeOk(Cl.uint(1));
    });
  });

  describe("complete-escrow", () => {
    beforeEach(() => {
      // Create an escrow
      simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(DEADLINE_BLOCKS),

        ],
        alice
      );
    });

    it("allows counterparty to claim escrow funds", () => {
      const bobBalanceBefore = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(bob)],
        bob
      );

      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "complete-escrow",
        [Cl.uint(0)],
        bob
      );

      expect(result).toBeOk(Cl.bool(true));

      const bobBalanceAfter = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(bob)],
        bob
      );

      // Bob's balance should increase by SBTC_AMOUNT
      const beforeAmount = bobBalanceBefore.result as any;
      const afterAmount = bobBalanceAfter.result as any;

      expect(Number(afterAmount.value)).toBe(
        Number(beforeAmount.value) + SBTC_AMOUNT
      );
    });

    it("updates escrow status to COMPLETED", () => {
      simnet.callPublicFn(
        "sbtc-escrow",
        "complete-escrow",
        [Cl.uint(0)],
        bob
      );

      const escrow = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "get-escrow",
        [Cl.uint(0)],
        bob
      );

      // Extract the tuple from the some wrapper
      expect(escrow.result).toBeSome(
        Cl.tuple({
          initiator: Cl.principal(alice),
          counterparty: Cl.principal(bob),
          "sbtc-amount": Cl.uint(SBTC_AMOUNT),
          deadline: Cl.uint(simnet.blockHeight + DEADLINE_BLOCKS - 1),
          status: Cl.uint(1), // STATUS_COMPLETED
          "created-at": Cl.uint(simnet.blockHeight - 1),
        })
      );
    });

    it("rejects completion by non-counterparty", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "complete-escrow",
        [Cl.uint(0)],
        alice // Alice is initiator, not counterparty
      );

      expect(result).toBeErr(Cl.uint(100)); // ERR_UNAUTHORIZED
    });

    it("rejects double completion", () => {
      // First completion
      simnet.callPublicFn(
        "sbtc-escrow",
        "complete-escrow",
        [Cl.uint(0)],
        bob
      );

      // Second completion attempt
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "complete-escrow",
        [Cl.uint(0)],
        bob
      );

      expect(result).toBeErr(Cl.uint(104)); // ERR_ALREADY_COMPLETED
    });
  });

  describe("cancel-expired-escrow", () => {
    beforeEach(() => {
      // Create an escrow
      simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(DEADLINE_BLOCKS),

        ],
        alice
      );
    });

    it("allows initiator to reclaim funds after deadline", () => {
      const aliceBalanceBefore = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(alice)],
        alice
      );

      // Mine blocks past deadline
      simnet.mineEmptyBlocks(DEADLINE_BLOCKS + 1);

      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "cancel-expired-escrow",
        [Cl.uint(0)],
        alice
      );

      expect(result).toBeOk(Cl.bool(true));

      const aliceBalanceAfter = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(alice)],
        alice
      );

      // Alice's balance should be restored
      const beforeAmount = aliceBalanceBefore.result as any;
      const afterAmount = aliceBalanceAfter.result as any;

      expect(Number(afterAmount.value)).toBe(
        Number(beforeAmount.value) + SBTC_AMOUNT
      );
    });

    it("rejects cancellation before deadline", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "cancel-expired-escrow",
        [Cl.uint(0)],
        alice
      );

      expect(result).toBeErr(Cl.uint(103)); // ERR_NOT_EXPIRED
    });

    it("rejects cancellation by non-initiator", () => {
      simnet.mineEmptyBlocks(DEADLINE_BLOCKS + 1);

      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "cancel-expired-escrow",
        [Cl.uint(0)],
        bob // Bob is counterparty, not initiator
      );

      expect(result).toBeErr(Cl.uint(100)); // ERR_UNAUTHORIZED
    });

    it("updates escrow status to CANCELLED", () => {
      simnet.mineEmptyBlocks(DEADLINE_BLOCKS + 1);

      simnet.callPublicFn(
        "sbtc-escrow",
        "cancel-expired-escrow",
        [Cl.uint(0)],
        alice
      );

      const escrow = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "get-escrow",
        [Cl.uint(0)],
        alice
      );

      // Extract the tuple from the some wrapper
      // Escrow created at block 4, deadline = 4 + 100 = 104
      // After mining 101 blocks, current block = 105
      expect(escrow.result).toBeSome(
        Cl.tuple({
          initiator: Cl.principal(alice),
          counterparty: Cl.principal(bob),
          "sbtc-amount": Cl.uint(SBTC_AMOUNT),
          deadline: Cl.uint(104), // Created at 4, deadline-blocks 100
          status: Cl.uint(2), // STATUS_CANCELLED
          "created-at": Cl.uint(4),
        })
      );
    });
  });

  // Issue #4 fix: mutual cancellation now requires two-step consent.
  // propose-cancel records the first party's intent; confirm-cancel executes
  // only when the OTHER party confirms, ensuring both parties must consent.
  describe("two-step mutual cancel (propose-cancel + confirm-cancel)", () => {
    beforeEach(() => {
      // Create an escrow
      simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(DEADLINE_BLOCKS),

        ],
        alice
      );
    });

    it("initiator can propose cancel", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "propose-cancel",
        [Cl.uint(0)],
        alice
      );
      expect(result).toBeOk(Cl.bool(true));
    });

    it("counterparty can propose cancel", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "propose-cancel",
        [Cl.uint(0)],
        bob
      );
      expect(result).toBeOk(Cl.bool(true));
    });

    it("rejects propose-cancel by unauthorized user", () => {
      const charlie = accounts.get("wallet_3")!;
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "propose-cancel",
        [Cl.uint(0)],
        charlie
      );
      expect(result).toBeErr(Cl.uint(100)); // ERR_UNAUTHORIZED
    });

    it("rejects confirm-cancel when no proposal exists", () => {
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "confirm-cancel",
        [Cl.uint(0)],
        bob
      );
      expect(result).toBeErr(Cl.uint(110)); // ERR_CANCEL_NOT_PROPOSED
    });

    it("rejects confirm-cancel by the same party who proposed", () => {
      // Alice proposes
      simnet.callPublicFn(
        "sbtc-escrow",
        "propose-cancel",
        [Cl.uint(0)],
        alice
      );
      // Alice tries to confirm her own proposal — must fail
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "confirm-cancel",
        [Cl.uint(0)],
        alice
      );
      expect(result).toBeErr(Cl.uint(100)); // ERR_UNAUTHORIZED
    });

    it("rejects confirm-cancel by unauthorized third party", () => {
      const charlie = accounts.get("wallet_3")!;
      // Alice proposes
      simnet.callPublicFn(
        "sbtc-escrow",
        "propose-cancel",
        [Cl.uint(0)],
        alice
      );
      // Charlie (not a party) tries to confirm — must fail
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "confirm-cancel",
        [Cl.uint(0)],
        charlie
      );
      expect(result).toBeErr(Cl.uint(100)); // ERR_UNAUTHORIZED
    });

    it("completes mutual cancel when both parties consent (initiator proposes, counterparty confirms)", () => {
      const aliceBalanceBefore = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(alice)],
        alice
      );

      // Step 1: Alice (initiator) proposes cancel
      simnet.callPublicFn(
        "sbtc-escrow",
        "propose-cancel",
        [Cl.uint(0)],
        alice
      );

      // Step 2: Bob (counterparty) confirms
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "confirm-cancel",
        [Cl.uint(0)],
        bob
      );

      expect(result).toBeOk(Cl.bool(true));

      // Alice should be refunded
      const aliceBalanceAfter = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(alice)],
        alice
      );
      const beforeAmount = aliceBalanceBefore.result as any;
      const afterAmount = aliceBalanceAfter.result as any;
      expect(Number(afterAmount.value)).toBe(
        Number(beforeAmount.value) + SBTC_AMOUNT
      );
    });

    it("completes mutual cancel when both parties consent (counterparty proposes, initiator confirms)", () => {
      const aliceBalanceBefore = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(alice)],
        alice
      );

      // Step 1: Bob (counterparty) proposes cancel
      simnet.callPublicFn(
        "sbtc-escrow",
        "propose-cancel",
        [Cl.uint(0)],
        bob
      );

      // Step 2: Alice (initiator) confirms
      const { result } = simnet.callPublicFn(
        "sbtc-escrow",
        "confirm-cancel",
        [Cl.uint(0)],
        alice
      );

      expect(result).toBeOk(Cl.bool(true));

      // Alice should be refunded
      const aliceBalanceAfter = simnet.callReadOnlyFn(
        "mock-sbtc",
        "get-balance",
        [Cl.principal(alice)],
        alice
      );
      const beforeAmount = aliceBalanceBefore.result as any;
      const afterAmount = aliceBalanceAfter.result as any;
      expect(Number(afterAmount.value)).toBe(
        Number(beforeAmount.value) + SBTC_AMOUNT
      );
    });

    it("escrow status is CANCELLED after successful mutual cancel", () => {
      simnet.callPublicFn("sbtc-escrow", "propose-cancel", [Cl.uint(0)], alice);
      simnet.callPublicFn("sbtc-escrow", "confirm-cancel", [Cl.uint(0)], bob);

      const escrow = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "get-escrow",
        [Cl.uint(0)],
        alice
      );

      expect(escrow.result).toBeSome(
        Cl.tuple({
          initiator: Cl.principal(alice),
          counterparty: Cl.principal(bob),
          "sbtc-amount": Cl.uint(SBTC_AMOUNT),
          deadline: Cl.uint(simnet.blockHeight + DEADLINE_BLOCKS - 2),
          status: Cl.uint(2), // STATUS_CANCELLED
          "created-at": Cl.uint(simnet.blockHeight - 2),
        })
      );
    });

    it("cancel proposal is cleared after successful confirm-cancel", () => {
      simnet.callPublicFn("sbtc-escrow", "propose-cancel", [Cl.uint(0)], alice);
      simnet.callPublicFn("sbtc-escrow", "confirm-cancel", [Cl.uint(0)], bob);

      const proposal = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "get-cancel-proposal",
        [Cl.uint(0)],
        alice
      );

      // Proposal map entry should be deleted
      expect(proposal.result).toBeNone();
    });
  });

  describe("read-only functions", () => {
    beforeEach(() => {
      simnet.callPublicFn(
        "sbtc-escrow",
        "create-escrow",
        [
          Cl.principal(bob),
          Cl.uint(SBTC_AMOUNT),
          Cl.uint(DEADLINE_BLOCKS),

        ],
        alice
      );
    });

    it("is-expired returns false before deadline", () => {
      const { result } = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "is-expired",
        [Cl.uint(0)],
        alice
      );

      expect(result).toBeOk(Cl.bool(false));
    });

    it("is-expired returns true after deadline", () => {
      simnet.mineEmptyBlocks(DEADLINE_BLOCKS + 1);

      const { result } = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "is-expired",
        [Cl.uint(0)],
        alice
      );

      expect(result).toBeOk(Cl.bool(true));
    });

    it("blocks-until-deadline returns correct value", () => {
      const { result } = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "blocks-until-deadline",
        [Cl.uint(0)],
        alice
      );

      expect(result).toBeOk(Cl.uint(DEADLINE_BLOCKS));
    });

    it("blocks-until-deadline returns 0 after expiry", () => {
      simnet.mineEmptyBlocks(DEADLINE_BLOCKS + 10);

      const { result } = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "blocks-until-deadline",
        [Cl.uint(0)],
        alice
      );

      expect(result).toBeOk(Cl.uint(0));
    });

    it("get-status-string returns correct status", () => {
      const { result: pending } = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "get-status-string",
        [Cl.uint(0)],
        alice
      );

      expect(pending).toStrictEqual(Cl.stringAscii("PENDING"));

      // Complete escrow
      simnet.callPublicFn(
        "sbtc-escrow",
        "complete-escrow",
        [Cl.uint(0)],
        bob
      );

      const { result: completed } = simnet.callReadOnlyFn(
        "sbtc-escrow",
        "get-status-string",
        [Cl.uint(1)],
        alice
      );

      expect(completed).toStrictEqual(Cl.stringAscii("COMPLETED"));
    });
  });
});
