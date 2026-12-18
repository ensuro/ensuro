// SPDX-License-Identifier: Apache-2.0

pragma solidity ^0.8.28;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {SignedMath} from "@openzeppelin/contracts/utils/math/SignedMath.sol";

/**
 * @title ETKLib
 * @notice Library with different datatypes and utils used by the eToken contract
 * @custom:security-contact security@ensuro.co
 * @author Ensuro
 */
library ETKLib {
  using SafeCast for uint256;
  using ETKLib for Scale;

  type Scale is uint96;

  uint256 private constant SECONDS_PER_YEAR = 365 days;
  Scale private constant SCALE_INITIAL = Scale.wrap(1e14);
  uint256 private constant MIN_SCALE = 1e6; // 0.0000000001 == 1e-12 in wad = SCALE_INITIAL / 1e8
  uint256 internal constant WAD = 1e18;
  int256 internal constant SWAD = 1e18;

  // solhint-disable-next-line gas-struct-packing
  struct ScaledAmount {
    uint128 amount; // amount before applying any factor to take it to current value
    Scale scale; // in Wad - factor used to compute the current value from the amount at the lastUpdate time
    uint32 lastUpdate; // Timestamp when the scale was computed. From that point to 'now', we increase with at a
    // given interestRate.
  }

  struct Scr {
    uint128 scr; // amount - Capital locked as Solvency Capital Requirement of backed up policies
    uint128 interestRate; // in Wad - Interest rate received in exchange of solvency capital
  }

  error ScaleTooSmall(uint256 rejectedScale); // Scale too small, can lead to rounding errors

  /**
   * @notice Returns the result of a * b / c using full-precision arithmetic (signed version).
   * @dev Reverts if the result is outside [type(int256).min + 1, type(int256).max].
   *      type(int256).min is intentionally rejected because it is unreachable for valid
   *      protocol amounts and has no valid use in this contract.
   */
  function _mulDiv(int256 a, int256 b, int256 c) internal pure returns (int256) {
    uint256 result = Math.mulDiv(SignedMath.abs(a), SignedMath.abs(b), SignedMath.abs(c));
    bool negative = ((a < 0) != (b < 0)) != (c < 0);
    int256 signedResult = result.toInt256();
    return negative ? -signedResult : signedResult;
  }

  /*** BEGIN Scale functions ***/

  /**
   * @notice Converts a "scaled amount" (raw value, without applying earnings) to the current value after
   *      after applying the scale.
   * @param scaledAmount The `scaled amount` as the ones stored in `$._balances`
   * @param scale        The scale to apply.
   * @return The current amount, that results of `scaledAmount * scale`
   */
  function toCurrent(Scale scale, uint256 scaledAmount) internal pure returns (uint256) {
    return Math.mulDiv(scaledAmount, scale.toUint256(), WAD);
  }

  /**
   * @notice Converts a "scaled amount" (raw value, without applying earnings) to the current value after
   *      after applying the scale, rounding to the ceil
   * @param scaledAmount The `scaled amount` as the ones stored in `$._balances`
   * @param scale        The scale to apply.
   * @return The current amount, that results of `scaledAmount * scale`
   */
  function toCurrentCeil(Scale scale, uint256 scaledAmount) internal pure returns (uint256) {
    return Math.mulDiv(scaledAmount, scale.toUint256(), WAD, Math.Rounding.Ceil);
  }

  /**
   * @notice Converts a "current amount" (user-facing value, after applying earnings/scale) into a scaled amount (raw value).
   * @dev Un-applies the scale (in WAD): `scaled = currentAmount * WAD / scale`.
   * @param scale The scale (WAD) to un-apply.
   * @param currentAmount The current amount as obtained from balanceOf() or totalSupply().
   * @return scaledAmount The scaled amount (raw value).
   */
  function toScaled(Scale scale, uint256 currentAmount) internal pure returns (uint256) {
    return Math.mulDiv(currentAmount, WAD, scale.toUint256());
  }

  /**
   * @notice Same as {toScaled}, but rounds up when there is a non-zero remainder.
   * @dev `scaled = ceil(currentAmount * WAD / scale)`.
   * @param scale The scale (WAD) to un-apply.
   * @param currentAmount The current amount as obtained from balanceOf() or totalSupply().
   * @return scaledAmount The scaled amount (raw value), rounded up.
   */
  function toScaledCeil(Scale scale, uint256 currentAmount) internal pure returns (uint256) {
    return Math.mulDiv(currentAmount, WAD, scale.toUint256(), Math.Rounding.Ceil);
  }

  /**
   * @notice Returns a `newScale = scale * (1 + factor)`
   *
   * @param scale The base scale.
   * @param factor The multiplicative increment, in WAD.
   * @return newScale The updated scale.
   */
  function grow(Scale scale, uint256 factor) internal pure returns (Scale newScale) {
    return Scale.wrap(Math.mulDiv(scale.toUint256(), factor + WAD, WAD).toUint96());
  }

  /**
   * @notice Returns a `newScale = scale + factor`.
   *
   * @param scale The base scale.
   * @param factor The additive increment (same units as `scale`).
   * @return newScale The updated scale.
   */
  function add(Scale scale, uint256 factor) internal pure returns (Scale newScale) {
    return Scale.wrap((scale.toUint256() + factor).toUint96());
  }

  /**
   * @notice Returns a `newScale = scale + factor`, allowing it to increase or decrease.
   *         Reverts if the resulting scale would be below `MIN_SCALE`.
   * @param scale The base scale.
   * @param factor The signed additive increment (same units as `scale`).
   * @return newScale The updated scale.
   */
  function add(Scale scale, int256 factor) internal pure returns (Scale newScale) {
    uint256 newScaleInt = uint256(int256(scale.toUint256()) + factor);
    require(newScaleInt >= MIN_SCALE, ScaleTooSmall(newScaleInt));
    return Scale.wrap(newScaleInt.toUint96());
  }

  /**
   * @notice Unwraps {Scale} into uint256.
   */
  function toUint256(Scale scale) internal pure returns (uint256) {
    return Scale.unwrap(scale);
  }

  /*** BEGIN ScaledAmount functions ***/

  /**
   * @notice Computes the scale of the scaledAmount projecting the last recorded value to the future asumming linear rate
   */
  function projectScale(ScaledAmount storage scaledAmount, uint256 interestRate) internal view returns (Scale) {
    uint32 now_ = uint32(block.timestamp);
    if (scaledAmount.lastUpdate < now_) {
      return scaledAmount.scale.grow((interestRate * uint256(now_ - scaledAmount.lastUpdate)) / SECONDS_PER_YEAR);
    } else {
      return scaledAmount.scale;
    }
  }

  /**
   * @notice Computes the scale of the scaledAmount projecting the last recorded value to the future asumming linear rate
   */
  function projectScale(ScaledAmount storage scaledAmount, Scr storage scr) internal view returns (Scale ret) {
    uint256 scrEarnings = earnings(scr, scaledAmount.lastUpdate);
    if (scrEarnings == 0) return scaledAmount.scale;
    ret = scaledAmount.scale.add(Math.mulDiv(scrEarnings, WAD, uint256(scaledAmount.amount)));
  }

  function init(ScaledAmount storage scaledAmount) internal {
    scaledAmount.scale = SCALE_INITIAL;
    scaledAmount.amount = 0;
    scaledAmount.lastUpdate = uint32(block.timestamp);
  }

  /**
   * @notice Internal helper to add `amount` (current units) to a {ScaledAmount} using a given `scale`.
   *
   * @return newScaledAmount Updated in-memory struct (caller is expected to store it).
   * @return scaledAdd Amount converted to scaled units (rounded down).
   *
   * @custom:pre `uint256(scale) != 0`
   * @custom:pre `uint256(scaledAmount.amount) + scale.toScaled(amount)` fits in uint128
   */
  function _add(
    ScaledAmount storage scaledAmount,
    uint256 amount,
    Scale scale
  ) internal view returns (ScaledAmount memory newScaledAmount, uint256 scaledAdd) {
    scaledAdd = scale.toScaled(amount);
    return (
      ScaledAmount({
        scale: scale,
        amount: (uint256(scaledAmount.amount) + scaledAdd).toUint128(),
        lastUpdate: uint32(block.timestamp)
      }),
      scaledAdd
    );
  }

  /**
   * @notice Subtracts `amount` (current units) from a {ScaledAmount} using the provided `scale`.
   *
   * @dev It uses `toScaledCeil` (round up) to avoid leaving dust due to rounding. If the ceil conversion
   * would underflow by 1 unit, it retries with `toScaled` (round down).
   *
   * @param scaledAmount The storage record to update.
   * @param amount Amount expressed in current units.
   * @param scale Scale (wad) to use to convert `amount` into scaled units.
   * @return newScaledAmount Updated in-memory struct (caller is expected to store it).
   * @return scaledSub The subtracted value expressed in scaled units (ceil, or floor in the retry path).
   *
   * @custom:pre `uint256(scale) != 0`
   * @custom:pre `scale.toScaledCeil(amount) <= scaledAmount.amount` OR `scale.toScaled(amount) <= scaledAmount.amount`
   */
  function _sub(
    ScaledAmount storage scaledAmount,
    uint256 amount,
    Scale scale
  ) internal view returns (ScaledAmount memory newScaledAmount, uint256 scaledSub) {
    scaledSub = scale.toScaledCeil(amount);
    uint256 oldAmount = uint256(scaledAmount.amount);
    uint256 newAmount = oldAmount - scaledSub;
    if (newAmount == 0) {
      // Reset scale if amount == 0
      scale = SCALE_INITIAL;
    }
    return (
      ScaledAmount({scale: scale, amount: newAmount.toUint128(), lastUpdate: uint32(block.timestamp)}),
      scaledSub
    );
  }

  /**
   * @notice Adds `amount` (current units) projecting the scale forward using a linear `interestRate`.
   */
  function add(
    ScaledAmount storage scaledAmount,
    uint256 amount,
    uint256 interestRate
  ) internal view returns (ScaledAmount memory newScaledAmount, uint256 scaledAdd) {
    return _add(scaledAmount, amount, projectScale(scaledAmount, interestRate));
  }

  /**
   * @notice Subtracts `amount` (current units) projecting the scale forward using a linear `interestRate`.
   */
  function sub(
    ScaledAmount storage scaledAmount,
    uint256 amount,
    uint256 interestRate
  ) internal view returns (ScaledAmount memory newScaledAmount, uint256 scaledSub) {
    return _sub(scaledAmount, amount, projectScale(scaledAmount, interestRate));
  }

  /**
   * @notice Adds `amount` (current units) projecting the scale forward using SCR earnings.
   */
  function add(
    ScaledAmount storage scaledAmount,
    uint256 amount,
    Scr storage scr
  ) internal view returns (ScaledAmount memory newScaledAmount, uint256 scaledAdd) {
    return _add(scaledAmount, amount, projectScale(scaledAmount, scr));
  }

  /**
   * @notice Subtracts `amount` (current units) projecting the scale forward using SCR earnings.
   */
  function sub(
    ScaledAmount storage scaledAmount,
    uint256 amount,
    Scr storage scr
  ) internal view returns (ScaledAmount memory newScaledAmount, uint256 scaledSub) {
    return _sub(scaledAmount, amount, projectScale(scaledAmount, scr));
  }

  /**
   * @notice Applies a discrete signed change (in current units) to the scale, and also accounts for SCR earnings accrued
   * since `scaledAmount.lastUpdate`.
   *
   * @param amount Signed discrete change in current units.
   * @return newScaledAmount Updated in-memory struct with the same stored `amount`, but an adjusted `scale`.
   *
   * @custom:pre `scaledAmount.amount != 0` (required to compute proportional scale change)
   */
  function discreteChange(
    ScaledAmount storage scaledAmount,
    int256 amount,
    Scr storage scr
  ) internal view returns (ScaledAmount memory newScaledAmount) {
    // Adds to the discrete change what was earned from SCR returns
    amount += int256(earnings(scr, scaledAmount.lastUpdate));
    Scale newScale = scaledAmount.scale.add(_mulDiv(amount, SWAD, int256(uint256(scaledAmount.amount))));
    if (Scale.unwrap(newScale) < MIN_SCALE) revert ScaleTooSmall(Scale.unwrap(newScale));
    return ScaledAmount({amount: scaledAmount.amount, scale: newScale, lastUpdate: uint32(block.timestamp)});
  }

  /**
   * @notice Returns the minimum current value representable by `scaledAmount.amount` under the minimum scale.
   */
  function minValue(ScaledAmount storage scaledAmount) internal view returns (uint256) {
    return Math.mulDiv(uint256(scaledAmount.amount), MIN_SCALE, WAD, Math.Rounding.Ceil);
  }
  /*** END ScaledAmount functions ***/

  /*** BEGIN Scr functions ***/
  /**
   * @notice Adds SCR and updates the weighted-average `interestRate`.
   *
   * @param scrAmount_ Amount of SCR to add.
   * @param policyInterestRate Annualized rate (wad) associated with `scrAmount_`.
   * @return modifiedScr New in-memory SCR struct reflecting the addition.
   *
   * @custom:pre If `scr.scr != 0`, then `uint256(scr.scr) + scrAmount_` fits in uint256
   * @custom:pre `policyInterestRate` is expressed in wad
   */
  function add(
    Scr storage scr,
    uint256 scrAmount_,
    uint256 policyInterestRate
  ) internal view returns (Scr memory modifiedScr) {
    if (scr.scr == 0) {
      return Scr({scr: scrAmount_.toUint128(), interestRate: policyInterestRate.toUint128()});
    } else {
      uint256 origScr = uint256(scr.scr);
      uint256 newScr = origScr + scrAmount_;
      // newInterestRate = (oldInterestRate * oldScr + policyInterestRate * scrAmount_) / newScr
      uint256 newInterestRate = Math.mulDiv(
        Math.mulDiv(uint256(scr.interestRate), origScr, WAD) + Math.mulDiv(policyInterestRate, scrAmount_, WAD),
        WAD,
        newScr
      );

      return Scr({scr: newScr.toUint128(), interestRate: newInterestRate.toUint128()});
    }
  }

  /**
   * @notice Subtracts SCR and updates the weighted-average `interestRate`.
   *
   * @param scrAmount_ Amount of SCR to remove.
   * @param policyInterestRate Annualized rate (wad) associated with `scrAmount_`.
   * @return modifiedScr New in-memory SCR struct reflecting the subtraction.
   *
   * @custom:pre `scrAmount_ <= scr.scr`
   */
  function sub(
    Scr storage scr,
    uint256 scrAmount_,
    uint256 policyInterestRate
  ) internal view returns (Scr memory modifiedScr) {
    if (scr.scr == scrAmount_) {
      return Scr({scr: 0, interestRate: 0});
    } else {
      uint256 origScr = uint256(scr.scr);
      uint256 newScr = origScr - scrAmount_;
      // newInterestRate = (oldInterestRate * oldScr - scrAmount_ * policyInterestRate) / newScr
      uint256 newInterestRate = Math.mulDiv(
        Math.mulDiv(uint256(scr.interestRate), origScr, WAD) - Math.mulDiv(policyInterestRate, scrAmount_, WAD),
        WAD,
        newScr
      );

      return Scr({scr: newScr.toUint128(), interestRate: newInterestRate.toUint128()});
    }
  }

  /**
   * @notice Returns the earnings of the SCR since a given date
   */
  function earnings(Scr storage scr, uint32 since) internal view returns (uint256) {
    return
      Math.mulDiv(
        uint256(scr.scr),
        (uint256(scr.interestRate) * (block.timestamp - uint256(since))) / SECONDS_PER_YEAR,
        WAD
      );
  }

  /**
   * @notice Returns liquid funds available given `totalSupply`, excluding locked SCR.
   *
   * @param totalSupply Total supply expressed in current units.
   * @return available `max(totalSupply - scr.scr, 0)`.
   */
  function fundsAvailable(Scr storage scr, uint256 totalSupply) internal view returns (uint256) {
    uint256 scr_ = uint256(scr.scr);
    if (totalSupply > scr_) return totalSupply - scr_;
    else return 0;
  }

  /**
   * @notice Returns the SCR amount (locked capital) in current units.
   */
  function scrAmount(Scr storage scr) internal view returns (uint256) {
    return uint256(scr.scr);
  }

  /*** END Scr functions ***/
}
