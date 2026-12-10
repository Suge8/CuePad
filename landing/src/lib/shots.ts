import data from './shots.json';

export type ShotName = keyof typeof data;
export const shots: Record<ShotName, { width: number; height: number; widths: number[]; lang: boolean; dark: boolean }> = data;
