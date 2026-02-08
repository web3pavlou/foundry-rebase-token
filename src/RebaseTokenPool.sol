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

import {TokenPool} from "@chainlink/contracts-ccip/contracts/pools/TokenPool.sol";
import {Pool} from "@chainlink/contracts-ccip/contracts/libraries/Pool.sol";
import {IERC20} from "@openzeppelin/contracts@4.8.3/token/ERC20/IERC20.sol";
import {RebaseToken} from "../src/RebaseToken.sol";
import {Vault} from "../src/Vault.sol";
import {IRebaseToken} from "../src/interfaces/IRebaseToken.sol";

contract RebaseTokenPool is TokenPool {
    error RebaseTokenPool__RateTooLarge(uint256 userInterestRate);
    error RebaseTokenPool__WrongPoolData();

    uint256 private constant RATE_MASK = (uint256(1) << 248) - 1;
    constructor(
        IERC20 _token,
        uint8 localTokenDecimals,
        address[] memory _allowlist,
        address _rmnProxy,
        address _router
    ) TokenPool(_token, localTokenDecimals, _allowlist, _rmnProxy, _router) {}

    function lockOrBurn(Pool.LockOrBurnInV1 calldata lockOrBurnIn)
        public
        override
        returns (Pool.LockOrBurnOutV1 memory lockOrBurnOut)
    {
        _validateLockOrBurn(lockOrBurnIn);
        uint256 userInterestRate = IRebaseToken(address(i_token)).getUserInterestRate(lockOrBurnIn.originalSender);
        IRebaseToken(address(i_token)).burn(address(this), lockOrBurnIn.amount);

        emit LockedOrBurned(lockOrBurnIn.remoteChainSelector, address(i_token), msg.sender, lockOrBurnIn.amount);

        lockOrBurnOut = Pool.LockOrBurnOutV1({
            destTokenAddress: getRemoteToken(lockOrBurnIn.remoteChainSelector),
            destPoolData: _packPoolData(i_tokenDecimals, userInterestRate)
        });
    }

    function releaseOrMint(Pool.ReleaseOrMintInV1 calldata releaseOrMintIn)
        public
        override
        returns (Pool.ReleaseOrMintOutV1 memory)
    {
        (uint8 remoteDecimals, uint256 userInterestRate) = _unpackPoolData(releaseOrMintIn.sourcePoolData);
        uint256 localAmount = _calculateLocalAmount(releaseOrMintIn.sourceDenominatedAmount, remoteDecimals);
        _validateReleaseOrMint(releaseOrMintIn, localAmount);
        IRebaseToken(address(i_token)).mint(releaseOrMintIn.receiver, localAmount, userInterestRate);

        emit ReleasedOrMinted(
            releaseOrMintIn.remoteChainSelector, address(i_token), msg.sender, releaseOrMintIn.receiver, localAmount
        );

        return Pool.ReleaseOrMintOutV1({destinationAmount: localAmount});
    }

    function _packPoolData(uint8 decimals, uint256 userInterestRate) internal pure returns (bytes memory) {
        if (userInterestRate > RATE_MASK) revert RebaseTokenPool__RateTooLarge(userInterestRate);
        uint256 packed = (uint256(decimals) << 248 | userInterestRate);
        return abi.encode(packed); // 32 bytes total
    }

    function _unpackPoolData(bytes memory data) internal pure returns (uint8 decimals, uint256 userInterestRate) {
        if (data.length != 32) revert RebaseTokenPool__WrongPoolData();
        uint256 packed = abi.decode(data, (uint256));
        decimals = uint8(packed >> 248);
        userInterestRate = packed & RATE_MASK;
    }
}
