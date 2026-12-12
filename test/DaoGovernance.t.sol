// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {IGovernor} from "@openzeppelin/contracts/governance/IGovernor.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {GovernanceToken} from "../src/GovernanceToken.sol";
import {DAOGovernor} from "../src/DAOGovernor.sol";
import {Treasury} from "../src/Treasury.sol";
import {Deploy} from "../script/Deploy.s.sol";

contract DAOGovernanceTest is Test {
    GovernanceToken token;
    TimelockController timelock;
    DAOGovernor governor;
    Treasury treasury;
    Deploy.Config cfg;

    address alice = makeAddr("alice"); // large holder
    address bob = makeAddr("bob"); // below threshold and quorum
    address carol = makeAddr("carol"); // exactly enough to help quorum
    address grantee = makeAddr("grantee");

    string constant DESC = "Grant 1 ETH";

    function setUp() public {
        Deploy script = new Deploy();
        cfg = script.defaultConfig(address(this));
        // The script contract makes the calls here, so it is the temporary admin.
        (token, timelock, governor, treasury) = script.deploy(cfg, address(script));

        token.transfer(alice, 1_000_000e18);
        token.transfer(bob, 50_000e18);
        token.transfer(carol, 400_000e18);
        _delegate(alice);
        _delegate(bob);
        _delegate(carol);
        vm.deal(address(treasury), 10 ether);
        vm.warp(block.timestamp + 1);
    }

    function _delegate(address who) internal {
        vm.prank(who);
        token.delegate(who);
    }

    function _action(address target, bytes memory data)
        internal
        pure
        returns (address[] memory t, uint256[] memory v, bytes[] memory c)
    {
        t = new address[](1);
        v = new uint256[](1);
        c = new bytes[](1);
        t[0] = target;
        c[0] = data;
    }

    function _grant() internal view returns (address[] memory, uint256[] memory, bytes[] memory) {
        return _action(address(treasury), abi.encodeCall(Treasury.sendEth, (payable(grantee), 1 ether)));
    }

    function _propose() internal returns (uint256 id) {
        (address[] memory t, uint256[] memory v, bytes[] memory c) = _grant();
        vm.prank(alice);
        id = governor.propose(t, v, c, DESC);
    }

    function _vote(uint256 id, address who, uint8 support) internal {
        vm.prank(who);
        governor.castVote(id, support);
    }

    function _assertState(uint256 id, IGovernor.ProposalState s) internal view {
        assertEq(uint8(governor.state(id)), uint8(s));
    }

    function _pass() internal returns (uint256 id) {
        id = _propose();
        vm.warp(governor.proposalSnapshot(id) + 1);
        _vote(id, alice, 1);
        vm.warp(governor.proposalDeadline(id) + 1);
    }

    function _queue() internal {
        (address[] memory t, uint256[] memory v, bytes[] memory c) = _grant();
        governor.queue(t, v, c, keccak256(bytes(DESC)));
    }

    function _execute() internal {
        (address[] memory t, uint256[] memory v, bytes[] memory c) = _grant();
        governor.execute(t, v, c, keccak256(bytes(DESC)));
    }

    function test_FullLifecycle() public {
        uint256 id = _propose();
        _assertState(id, IGovernor.ProposalState.Pending);
        vm.warp(governor.proposalSnapshot(id) + 1);
        _assertState(id, IGovernor.ProposalState.Active);
        _vote(id, alice, 1);
        vm.warp(governor.proposalDeadline(id) + 1);
        _assertState(id, IGovernor.ProposalState.Succeeded);
        _queue();
        _assertState(id, IGovernor.ProposalState.Queued);
        vm.warp(governor.proposalEta(id));
        _execute();
        _assertState(id, IGovernor.ProposalState.Executed);
        assertEq(grantee.balance, 1 ether);
    }

    function testFuzz_TimelockEnforcesDelay(uint256 wait) public {
        wait = bound(wait, 0, cfg.timelockDelay - 1);
        _pass();
        _queue();
        vm.warp(block.timestamp + wait);
        vm.expectPartialRevert(TimelockController.TimelockUnexpectedOperationState.selector);
        _execute();
    }

    function testFuzz_QuorumAndMajority(uint256 forVotes) public {
        address voter = makeAddr("voter");
        forVotes = bound(forVotes, 1, 2_000_000e18);
        token.transfer(voter, forVotes);
        _delegate(voter);
        vm.warp(block.timestamp + 1);

        uint256 id = _propose();
        vm.warp(governor.proposalSnapshot(id) + 1);
        _vote(id, voter, 1);
        vm.warp(governor.proposalDeadline(id) + 1);

        bool reached = forVotes >= cfg.supply * cfg.quorumPercent / 100;
        _assertState(id, reached ? IGovernor.ProposalState.Succeeded : IGovernor.ProposalState.Defeated);
    }

    function test_DefeatedWhenAgainstWins() public {
        uint256 id = _propose();
        vm.warp(governor.proposalSnapshot(id) + 1);
        _vote(id, carol, 1);
        _vote(id, alice, 0);
        vm.warp(governor.proposalDeadline(id) + 1);
        _assertState(id, IGovernor.ProposalState.Defeated);
        vm.expectPartialRevert(IGovernor.GovernorUnexpectedProposalState.selector);
        _queue();
    }

    function test_RevertWhen_BelowThreshold() public {
        (address[] memory t, uint256[] memory v, bytes[] memory c) = _grant();
        vm.prank(bob);
        vm.expectPartialRevert(IGovernor.GovernorInsufficientProposerVotes.selector);
        governor.propose(t, v, c, DESC);
    }

    function test_VotesBoughtAfterSnapshotDoNotCount() public {
        uint256 id = _propose();
        vm.warp(governor.proposalSnapshot(id) + 1);
        address late = makeAddr("late");
        token.transfer(late, 5_000_000e18);
        _delegate(late);
        vm.prank(late);
        assertEq(governor.castVote(id, 1), 0);
    }

    function test_LateQuorumExtendsDeadline() public {
        uint256 id = _propose();
        uint256 original = governor.proposalDeadline(id);
        vm.warp(original - 1);
        _vote(id, alice, 1);
        assertEq(governor.proposalDeadline(id), block.timestamp + cfg.lateQuorumExtension);
    }

    function test_ProposerCanCancelOnlyWhilePending() public {
        uint256 id = _propose();
        (address[] memory t, uint256[] memory v, bytes[] memory c) = _grant();
        vm.prank(alice);
        governor.cancel(t, v, c, keccak256(bytes(DESC)));
        _assertState(id, IGovernor.ProposalState.Canceled);
    }

    function test_GovernanceCanUpdateItsOwnSettings() public {
        (address[] memory t, uint256[] memory v, bytes[] memory c) =
            _action(address(governor), abi.encodeCall(governor.setVotingPeriod, (3 days)));
        vm.prank(alice);
        uint256 id = governor.propose(t, v, c, "Shorter voting");
        vm.warp(governor.proposalSnapshot(id) + 1);
        _vote(id, alice, 1);
        vm.warp(governor.proposalDeadline(id) + 1);
        governor.queue(t, v, c, keccak256("Shorter voting"));
        vm.warp(governor.proposalEta(id));
        governor.execute(t, v, c, keccak256("Shorter voting"));
        assertEq(governor.votingPeriod(), 3 days);
    }

    function test_RevertWhen_BypassingGovernance() public {
        vm.expectPartialRevert(Ownable.OwnableUnauthorizedAccount.selector);
        treasury.sendEth(payable(grantee), 1 ether);

        vm.expectPartialRevert(IGovernor.GovernorOnlyExecutor.selector);
        governor.setVotingPeriod(1);

        vm.expectRevert();
        timelock.schedule(address(treasury), 0, "", bytes32(0), bytes32(0), cfg.timelockDelay);
    }

    function test_RolesAreLockedDown() public view {
        assertTrue(timelock.hasRole(timelock.PROPOSER_ROLE(), address(governor)));
        assertTrue(timelock.hasRole(timelock.CANCELLER_ROLE(), address(governor)));
        assertTrue(timelock.hasRole(timelock.EXECUTOR_ROLE(), address(0)));
        assertTrue(timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), address(timelock)));
        assertFalse(timelock.hasRole(timelock.DEFAULT_ADMIN_ROLE(), address(this)));
        assertEq(treasury.owner(), address(timelock));
    }
}
