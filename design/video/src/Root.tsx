import React from "react";
import { Composition } from "remotion";
import { Film, FPS, DURATION } from "./Film";
import { Social, SHORT, TALL } from "./Social";

export const Root: React.FC = () => (
	<>
		<Composition id="en" component={Film} durationInFrames={DURATION} fps={FPS} width={1920} height={1080} defaultProps={{ lang: "en" as const }} />
		<Composition id="zh" component={Film} durationInFrames={DURATION} fps={FPS} width={1920} height={1080} defaultProps={{ lang: "zh" as const }} />
		{(["zh", "en"] as const).flatMap((lang) =>
			([15, 30] as const).map((cut) => (
				<Composition key={`${cut}-${lang}`} id={`social${cut}-${lang}`} component={Social} durationInFrames={cut === 15 ? SHORT : TALL} fps={FPS} width={1080} height={1920} defaultProps={{ lang, cut }} />
			)),
		)}
	</>
);
