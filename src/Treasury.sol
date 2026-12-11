// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20, SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Address} from "@openzeppelin/contracts/utils/Address.sol";

/// @notice Holds DAO funds. Only the owner (the timelock) can move them.
contract Treasury is Ownable {
    using SafeERC20 for IERC20;

    event EthSent(address indexed to, uint256 amount);
    event TokenSent(address indexed token, address indexed to, uint256 amount);

    constructor(address timelock) Ownable(timelock) {}

    receive() external payable {}

    function sendEth(address payable to, uint256 amount) external onlyOwner {
        emit EthSent(to, amount);
        Address.sendValue(to, amount);
    }

    function sendToken(IERC20 token, address to, uint256 amount) external onlyOwner {
        emit TokenSent(address(token), to, amount);
        token.safeTransfer(to, amount);
    }
}
