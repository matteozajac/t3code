import { requireNativeView, requireOptionalNativeModule } from "expo";
import type { ViewProps } from "react-native";

export type HoverEffectShape = "auto" | "capsule" | "circle" | "rect";

export interface HoverEffectProps {
  readonly shape?: HoverEffectShape;
  readonly disabled?: boolean;
}

const nativeControls = requireOptionalNativeModule<{
  readonly isVisionOS?: boolean;
  readonly ViewPrototypes?: { readonly T3NativeControls_HoverEffect?: unknown };
}>("T3NativeControls");

const IS_VISION_OS = nativeControls?.isVisionOS === true;

function resolveHoverEffect() {
  if (!IS_VISION_OS || !nativeControls?.ViewPrototypes?.T3NativeControls_HoverEffect) return null;
  try {
    return requireNativeView<ViewProps & Required<HoverEffectProps>>(
      "T3NativeControls",
      "HoverEffect",
    );
  } catch {
    return null;
  }
}
const NativeHoverEffect = resolveHoverEffect();

/** Gives gaze hover to the Pressable it sits in when VoiceOver cannot see that Pressable. */
export function HoverEffect(props: HoverEffectProps) {
  return NativeHoverEffect ? (
    <NativeHoverEffect
      pointerEvents="none"
      shape={props.shape ?? "auto"}
      disabled={props.disabled ?? false}
      style={{ position: "absolute", width: 0, height: 0 }}
    />
  ) : null;
}
