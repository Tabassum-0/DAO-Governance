// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {GovernanceToken} from "../src/GovernanceToken.sol";
import {DAOGovernor} from "../src/DAOGovernor.sol";
import {Treasury} from "../src/Treasury.sol";

contract Deploy is Script {
    struct Config {
        address tokenRecipient;
        uint256 supply;
        uint48 votingDelay;
        uint32 votingPeriod;
        uint256 proposalThreshold;
        uint256 quorumPercent;
        uint48 lateQuorumExtension;
        uint256 timelockDelay;
    }

    function defaultConfig(address recipient) public pure returns (Config memory) {
        return Config({
            tokenRecipient: recipient,
            supply: 10_000_000e18,
            votingDelay: 1 days,
            votingPeriod: 1 weeks,
            proposalThreshold: 100_000e18, // 1%
            quorumPercent: 4,
            lateQuorumExtension: 1 days,
            timelockDelay: 2 days
        });
    }

    function run() external {
        address recipient = vm.envAddress("TOKEN_RECIPIENT");
        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();
        (GovernanceToken token, TimelockController timelock, DAOGovernor governor, Treasury treasury) =
            deploy(defaultConfig(recipient), deployer);
        vm.stopBroadcast();

        console2.log("Token   ", address(token));
        console2.log("Timelock", address(timelock));
        console2.log("Governor", address(governor));
        console2.log("Treasury", address(treasury));
    }

    /// @param deployer the account making these calls; its admin role is temporary.
    function deploy(Config memory c, address deployer)
        public
        returns (GovernanceToken token, TimelockController timelock, DAOGovernor governor, Treasury treasury)
    {
        token = new GovernanceToken(c.tokenRecipient, c.supply);
        timelock = new TimelockController(c.timelockDelay, new address[](0), new address[](0), deployer);
        governor = new DAOGovernor(
            token, timelock, c.votingDelay, c.votingPeriod, c.proposalThreshold, c.quorumPercent, c.lateQuorumExtension
        );
        treasury = new Treasury(address(timelock));

        timelock.grantRole(timelock.PROPOSER_ROLE(), address(governor));
        timelock.grantRole(timelock.CANCELLER_ROLE(), address(governor));
        timelock.grantRole(timelock.EXECUTOR_ROLE(), address(0)); // anyone may execute once ready
        timelock.renounceRole(timelock.DEFAULT_ADMIN_ROLE(), deployer);
    }
}
