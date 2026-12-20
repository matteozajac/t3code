export type HoverEffectShape = "auto" | "capsule" | "circle" | "rect";

export interface HoverEffectProps {
  readonly shape?: HoverEffectShape;
  readonly disabled?: boolean;
}

export function HoverEffect(_props: HoverEffectProps) {
  return null;
}
