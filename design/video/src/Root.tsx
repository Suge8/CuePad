import React from "react";
import { Composition } from "remotion";
import { Film, FPS, DURATION } from "./Film";

export const Root: React.FC = () => (
	<>
		<Composition id="en" component={Film} durationInFrames={DURATION} fps={FPS} width={1920} height={1080} defaultProps={{ lang: "en" as const }} />
		<Composition id="zh" component={Film} durationInFrames={DURATION} fps={FPS} width={1920} height={1080} defaultProps={{ lang: "zh" as const }} />
	</>
);
