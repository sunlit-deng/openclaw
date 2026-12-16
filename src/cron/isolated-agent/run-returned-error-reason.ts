import { findErrorProperty, isFailoverError } from "../../agents/failover/error.js";
import type { FailoverReason } from "../../agents/failover/signal.js";
import { getReplyPayloadMetadata } from "../../auto-reply/reply-payload.js";
import type { ReplyPayload } from "../../shared/reply-payload.types.js";
import { resolveCronRunErrorReason } from "../run-error-reason.js";

export function resolveCronReturnedErrorReason(params: {
  payloads?: ReplyPayload[];
  operationCause?: unknown;
  provider?: string;
}): FailoverReason | undefined {
  const terminalProviderPayload = [...(params.payloads ?? [])]
    .toReversed()
    .find((payload) => getReplyPayloadMetadata(payload)?.terminalProviderError === true);
  const providerFailure = terminalProviderPayload
    ? getReplyPayloadMetadata(terminalProviderPayload)?.providerFailure
    : undefined;
  const operationFailureReason = findErrorProperty(params.operationCause, (candidate) =>
    isFailoverError(candidate) ? candidate.reason : undefined,
  );
  const structuredReason = operationFailureReason ?? providerFailure?.reason;
  if (structuredReason) {
    return structuredReason;
  }
  const providerErrorCode = providerFailure?.errorCode?.trim().toLowerCase();
  const providerErrorCodeReason =
    providerErrorCode === "server_is_overloaded"
      ? "overloaded"
      : providerErrorCode
        ? resolveCronRunErrorReason({ code: providerErrorCode }, params.provider)
        : undefined;
  if (providerErrorCodeReason === "overloaded" || providerErrorCodeReason === "rate_limit") {
    return providerErrorCodeReason;
  }
  return undefined;
}
