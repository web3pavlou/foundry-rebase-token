// Layout of Contract:
// version
// imports
// interfaces, libraries, contracts
// errors
// Type declarations
// State variables
// Events
// Modifiers
// Functions
// Layout of Functions:
// constructor
// receive function (if exists)
// fallback function (if exists)
// external
// public
// internal
// private
// view & pure functions

//SPDX-License-Identifier:MIT

pragma solidity ^0.8.28;

import {IRebaseToken} from "../src/interfaces/IRebaseToken.sol";

contract Vault {
    ////////////
    // Errors //
    ////////////
    error Vault__RedeemFailed();
    IRebaseToken private immutable i_rebaseToken;

    ///////////////
    // Events    //
    ///////////////
    event Deposit(address indexed user, uint256 value);
    event Redeem(address indexed user, uint256 value);

    // we need to pass the token address to the constructor
    // create a deposit function that mints token to the user equal to the amount of ETH the user has sent
    // create a redeem function that burns tokens from the user and sends the user ETH
    // create a way to add rewards to the vault
    constructor(IRebaseToken _rebaseToken) {
        i_rebaseToken = _rebaseToken;
    }

    receive() external payable {}

    /**
     * @notice Allows users to deposit ETH into the vault and mint rebaseTokens in return
     *
     */
    function deposit() external payable {
        //1. we need to use the amount of ETH the user has sent to mint tokens to the user
        uint256 interestRate = i_rebaseToken.getInterestRate();
        IRebaseToken(i_rebaseToken).mint(msg.sender, msg.value, interestRate);
        emit Deposit(msg.sender, msg.value);
    }

    /**
     * @notice Allows users to redeem their rebase token for ETH
     * @param _value The amount of rebase tokens to redeem
     */
    function redeem(uint256 _value) external {
        if (_value == type(uint256).max) {
            _value = i_rebaseToken.balanceOf(msg.sender);
        }
        // burn the tokens from the user
        IRebaseToken(i_rebaseToken).burn(msg.sender, _value);
        // send the user ETH
        (bool ok,) = payable(msg.sender).call{value: _value}("");
        if (!ok) revert Vault__RedeemFailed();
        emit Redeem(msg.sender, _value);
    }

    /**
     * @notice Get the address of the rebase token
     * @return The address of the rebase token
     */
    function getRebaseTokenAddress() external view returns (address) {
        return address(i_rebaseToken);
    }
}
