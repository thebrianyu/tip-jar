// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TipJar} from "../src/TipJar.sol";

/// An owner that is a contract and tries to re-enter withdraw() while it is being paid.
/// It deploys the jar itself, so it becomes the jar's owner.
contract ReentrantOwner {
    TipJar public jar;
    uint256 public timesPaid;
    bool public reentryCallSucceeded;

    constructor() {
        jar = new TipJar();
    }

    function startWithdraw() external {
        jar.withdraw();
    }

    // Runs automatically whenever this contract receives ETH, i.e. in the MIDDLE of withdraw().
    receive() external payable {
        timesPaid++;
        if (timesPaid == 1) {
            // Attack: call withdraw() again before the first call has finished.
            try jar.withdraw() {
                reentryCallSucceeded = true;
            } catch {}
        }
    }
}

/// An owner that is a contract with no way to accept ETH (no receive or fallback function).
contract RejectingOwner {
    TipJar public jar;

    constructor() {
        jar = new TipJar();
    }

    function startWithdraw() external {
        jar.withdraw();
    }
}

contract TipJarSecurityTest is Test {
    address tipper = makeAddr("tipper");

    function setUp() public {
        vm.deal(tipper, 10 ether);
    }

    // Reentrancy: the re-entered call runs, but finds an empty jar, so the owner is paid once.
    function test_ReentrancyCannotDoublePay() public {
        ReentrantOwner attacker = new ReentrantOwner();
        TipJar jar = attacker.jar();

        vm.prank(tipper);
        jar.tip{value: 1 ether}("hi");

        attacker.startWithdraw();

        assertTrue(attacker.reentryCallSucceeded()); // the second call was allowed to run...
        assertEq(address(attacker).balance, 1 ether); // ...but the owner only ever got the 1 ETH
        assertEq(jar.getBalance(), 0);
    }

    // An owner that can't accept ETH: withdraw reverts and the money stays stuck in the jar.
    function test_OwnerThatRejectsEthCannotWithdraw() public {
        RejectingOwner owner = new RejectingOwner();
        TipJar jar = owner.jar();

        vm.prank(tipper);
        jar.tip{value: 1 ether}("hi");

        vm.expectRevert(TipJar.TransferFailed.selector);
        owner.startWithdraw();

        assertEq(jar.getBalance(), 1 ether); // nothing lost, but nothing can get out either
    }

    // Anyone can withdraw-attempt; only the owner succeeds, even when called through a contract.
    function test_StrangerContractCannotWithdraw() public {
        ReentrantOwner realOwner = new ReentrantOwner();
        TipJar jar = realOwner.jar();
        vm.prank(tipper);
        jar.tip{value: 1 ether}("hi");

        RejectingOwner stranger = new RejectingOwner(); // a different contract, owns a different jar
        vm.prank(address(stranger));
        vm.expectRevert(TipJar.NotOwner.selector);
        jar.withdraw();
    }

    // Fuzz test: Foundry tries hundreds of random tip amounts and messages.
    function testFuzz_TipThenWithdrawPaysOwnerExactly(uint96 amount, string calldata message) public {
        vm.assume(amount > 0);
        vm.assume(bytes(message).length <= 140);

        ReentrantOwner owner = new ReentrantOwner();
        TipJar jar = owner.jar();
        vm.deal(tipper, amount);

        vm.prank(tipper);
        jar.tip{value: amount}(message);
        assertEq(jar.getBalance(), amount);

        owner.startWithdraw();
        assertEq(jar.getBalance(), 0);
        assertEq(address(owner).balance, amount);
    }
}
