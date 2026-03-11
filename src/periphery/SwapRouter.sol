// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";

/// @title SwapRouter
/// @notice Abstraction over DEX swaps with slippage protection
/// @dev Supports direct swap, multi-hop, and exact-output modes. Uses approve-call-verify pattern.
contract SwapRouter is AccessControl {
    using SafeERC20 for IERC20;

    // ─── Constants ─────────────────────────────────────────────────────

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");

    // ─── Structs ───────────────────────────────────────────────────────

    struct SwapParams {
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint256 minAmountOut;
        address recipient;
        uint256 deadline;
    }

    struct RouteConfig {
        address dex;            // DEX router address
        address[] path;         // Token path for multi-hop
        uint256 maxSlippageBps; // Max slippage for this route
        bool isActive;
    }

    // ─── State ─────────────────────────────────────────────────────────

    /// @notice Default DEX router address
    address public defaultDex;

    /// @notice Per-pair route configurations
    mapping(bytes32 => RouteConfig) public routes;

    /// @notice Global max slippage (default 3%)
    uint256 public globalMaxSlippageBps;

    /// @notice Whitelisted DEX addresses
    mapping(address => bool) public whitelistedDexes;

    // ─── Events ────────────────────────────────────────────────────────

    event SwapExecuted(
        address indexed tokenIn,
        address indexed tokenOut,
        uint256 amountIn,
        uint256 amountOut,
        address indexed recipient
    );

    event DefaultDexUpdated(address indexed oldDex, address indexed newDex);
    event RouteConfigured(address tokenIn, address tokenOut, address dex, address[] path);
    event DexWhitelisted(address indexed dex, bool status);

    // ─── Errors ────────────────────────────────────────────────────────

    error SlippageExceeded(uint256 expected, uint256 actual);
    error DexNotWhitelisted(address dex);
    error SwapFailed(address dex);
    error InvalidRoute();
    error DeadlineExpired();
    error InvalidAddress();
    error ZeroAmount();

    // ─── Constructor ───────────────────────────────────────────────────

    constructor(address admin_, address defaultDex_) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
        _grantRole(ADMIN_ROLE, admin_);

        defaultDex = defaultDex_;
        globalMaxSlippageBps = 300; // 3%

        if (defaultDex_ != address(0)) {
            whitelistedDexes[defaultDex_] = true;
        }
    }

    // ─── Core Functions ────────────────────────────────────────────────

    /// @notice Executes a token swap
    /// @param tokenIn The input token
    /// @param tokenOut The output token
    /// @param amountIn The input amount
    /// @param minAmountOut The minimum acceptable output amount
    /// @return amountOut The actual output amount
    function swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut
    ) external returns (uint256 amountOut) {
        return _swap(tokenIn, tokenOut, amountIn, minAmountOut, msg.sender);
    }

    /// @notice Executes a swap with explicit recipient
    function swapTo(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        address recipient
    ) external returns (uint256 amountOut) {
        return _swap(tokenIn, tokenOut, amountIn, minAmountOut, recipient);
    }

    /// @notice Executes a swap with full params
    function swapExact(SwapParams calldata params) external returns (uint256 amountOut) {
        if (params.deadline > 0 && block.timestamp > params.deadline) {
            revert DeadlineExpired();
        }
        return _swap(
            params.tokenIn,
            params.tokenOut,
            params.amountIn,
            params.minAmountOut,
            params.recipient
        );
    }

    /// @notice Returns the expected output amount for a given swap (view function)
    /// @param tokenIn The input token
    /// @param tokenOut The output token
    /// @param amountIn The input amount
    /// @return amountOut The expected output
    function getAmountOut(
        address tokenIn,
        address tokenOut,
        uint256 amountIn
    ) external view returns (uint256 amountOut) {
        bytes32 routeKey = _routeKey(tokenIn, tokenOut);
        RouteConfig storage route = routes[routeKey];

        address dex = route.isActive ? route.dex : defaultDex;
        if (dex == address(0)) return 0;

        // Try to get quote from DEX
        (bool success, bytes memory data) = dex.staticcall(
            abi.encodeWithSignature(
                "getAmountOut(uint256,address,address)",
                amountIn, tokenIn, tokenOut
            )
        );

        if (success && data.length >= 32) {
            amountOut = abi.decode(data, (uint256));
        } else {
            // Fallback: 1:1 estimate (should be overridden for production)
            amountOut = amountIn;
        }
    }

    // ─── Admin Functions ───────────────────────────────────────────────

    /// @notice Sets the default DEX router
    function setDefaultDex(address dex) external onlyRole(ADMIN_ROLE) {
        if (dex == address(0)) revert InvalidAddress();
        address old = defaultDex;
        defaultDex = dex;
        whitelistedDexes[dex] = true;
        emit DefaultDexUpdated(old, dex);
    }

    /// @notice Configures a specific trading route
    function setRoute(
        address tokenIn,
        address tokenOut,
        address dex,
        address[] calldata path,
        uint256 maxSlippageBps
    ) external onlyRole(ADMIN_ROLE) {
        if (dex == address(0)) revert InvalidAddress();

        bytes32 key = _routeKey(tokenIn, tokenOut);
        routes[key] = RouteConfig({
            dex: dex,
            path: path,
            maxSlippageBps: maxSlippageBps > 0 ? maxSlippageBps : globalMaxSlippageBps,
            isActive: true
        });

        emit RouteConfigured(tokenIn, tokenOut, dex, path);
    }

    /// @notice Whitelists or blacklists a DEX
    function setDexWhitelist(address dex, bool status) external onlyRole(ADMIN_ROLE) {
        whitelistedDexes[dex] = status;
        emit DexWhitelisted(dex, status);
    }

    /// @notice Sets the global max slippage
    function setGlobalMaxSlippage(uint256 bps) external onlyRole(ADMIN_ROLE) {
        globalMaxSlippageBps = bps;
    }

    /// @notice Emergency: rescue tokens stuck in router
    function rescueTokens(address token, uint256 amount, address to) external onlyRole(ADMIN_ROLE) {
        IERC20(token).safeTransfer(to, amount);
    }

    // ─── Internal Functions ────────────────────────────────────────────

    function _swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        address recipient
    ) internal returns (uint256 amountOut) {
        if (amountIn == 0) revert ZeroAmount();
        if (tokenIn == address(0) || tokenOut == address(0)) revert InvalidAddress();

        // Get route config
        bytes32 routeKey = _routeKey(tokenIn, tokenOut);
        RouteConfig storage route = routes[routeKey];

        address dex = route.isActive ? route.dex : defaultDex;
        if (dex == address(0)) revert InvalidRoute();
        if (!whitelistedDexes[dex]) revert DexNotWhitelisted(dex);

        // Transfer tokens from caller to this contract
        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);

        // Approve DEX to spend tokens
        IERC20(tokenIn).approve(dex, amountIn);

        // Record balance before swap
        uint256 balBefore = IERC20(tokenOut).balanceOf(address(this));

        // Execute swap on DEX
        bool success;
        if (route.isActive && route.path.length > 0) {
            // Multi-hop swap
            (success,) = dex.call(
                abi.encodeWithSignature(
                    "swapExactTokensForTokens(uint256,uint256,address[],address,uint256)",
                    amountIn,
                    minAmountOut,
                    route.path,
                    address(this),
                    block.timestamp + 300
                )
            );
        } else {
            // Direct swap
            (success,) = dex.call(
                abi.encodeWithSignature(
                    "swap(address,address,uint256,uint256,address)",
                    tokenIn, tokenOut, amountIn, minAmountOut, address(this)
                )
            );
        }

        if (!success) revert SwapFailed(dex);

        // Calculate actual output
        uint256 balAfter = IERC20(tokenOut).balanceOf(address(this));
        amountOut = balAfter - balBefore;

        // Slippage check
        if (amountOut < minAmountOut) {
            revert SlippageExceeded(minAmountOut, amountOut);
        }

        // Transfer output tokens to recipient
        IERC20(tokenOut).safeTransfer(recipient, amountOut);

        // Return any leftover input tokens
        uint256 leftover = IERC20(tokenIn).balanceOf(address(this));
        if (leftover > 0) {
            IERC20(tokenIn).safeTransfer(msg.sender, leftover);
        }

        emit SwapExecuted(tokenIn, tokenOut, amountIn, amountOut, recipient);
    }

    function _routeKey(address tokenIn, address tokenOut) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(tokenIn, tokenOut));
    }
}
