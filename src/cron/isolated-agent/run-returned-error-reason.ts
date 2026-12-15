import { findErrorProperty, isFailoverError } from "../../agents/failover/error.js";
import type { FailoverReason } from "../../agents/failover/signal.js";
import { getReplyPayloadMetadata } from "../../auto-reply/reply-payload.js";
import type { ReplyPayload } from "../../shared/reply-payload.types.js";
import { resolveCronRunErrorReason } from "../run-error-reason.js";

export function resolveCronReturnedErrorReason(params: {
  payloads?: ReplyPayload[];
  operationCause?: unknown;
  error?: string;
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
  const structuredReason = providerFailure?.reason ?? operationFailureReason;
  if (structuredReason) {
    return structuredReason;
  }
  const providerErrorReasons = [providerFailure?.errorCode, providerFailure?.rawError]
    .filter((value): value is string => typeof value === "string" && value.length > 0)
    .map((value) => resolveCronRunErrorReason(value, params.provider));
  const providerErrorReason = providerErrorReasons.find(
    (reason) => reason === "overloaded" || reason === "rate_limit",
  );
  if (providerErrorReason) {
    return providerErrorReason;
  }
  if (providerFailure) {
    return undefined;
  }
  const inferredTextReason = params.error
    ? resolveCronRunErrorReason(params.error, params.provider)
    : undefined;
  return inferredTextReason === "overloaded" || inferredTextReason === "rate_limit"
    ? inferredTextReason
    : undefined;
}
