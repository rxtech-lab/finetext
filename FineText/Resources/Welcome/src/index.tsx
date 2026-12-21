import React from 'react';
import {AbsoluteFill, Composition, Img, staticFile, registerRoot, useCurrentFrame} from 'remotion';

const ink = '#174966', sea = '#268B92', coral = '#F27651', gold = '#FFBF50';
const paper = '#FFFEF7', mist = '#C9DBDF', fps = 120;
const ease = (t: number, start: number, duration = 0.6) => {
  const p = Math.max(0, Math.min(1, (t - start) / duration));
  return p * p * (3 - 2 * p);
};
const box = (left: number, top: number, width: number, height: number): React.CSSProperties =>
  ({position: 'absolute', left, top, width, height});
const bar = (x: number, y: number, w: number, h: number, color: string, radius = h / 2) =>
  <div style={{...box(x,y,w,h), backgroundColor: color, borderRadius: radius}}/>;
const layer = (x: number, y: number, w: number, h: number, content: React.ReactNode,
               p = 1, angle = 0) =>
  <div style={{...box(x,y+38*(1-p),w,h), opacity: p, transform: 'rotate('+angle+'deg) scale('+(0.9+0.1*p)+')'}}>
    {content}
  </div>;
const card = (w: number, h: number) => <>
  {bar(0,14,w,h,'#14516524',30)}
  {bar(0,5,w,h,'#B5CED6',30)}
  {bar(0,0,w,h,paper,30)}
</>;

// MotionSwift caches the decoded artwork between frames.
const art = (name: string, w: number, h: number) =>
  (x: number, y: number, width = w) =>
    <Img src={staticFile(name+'.png')} style={box(x,y,width,width*h/w)}/>;

const background = art('background',1152,648);
const coast = art('coast',360,180);
const pen = art('pen',300,310);
const sparkle = art('sparkle',80,80);
const check = art('check',100,100);
const type = art('type',82,90);

function Draft(t: number) {
  const write = ease(t,0.55,1.15), underline = ease(t,2.1,1.15), lift = ease(t,3.3,0.8);
  return <>
    {layer(326,96,452,464,bar(0,0,452,464,'#F7BD60',30),ease(t,0),-9)}
    {layer(350,72,452,480,<>
      {card(452,480)}
      {type(44,37)}
      {bar(150,54,248*write,20,ink)}
      {bar(150,94,175*write,17,sea)}
      {coast(46,153)}
      {bar(46,367,348,14,mist)}
      {bar(46,405,273*underline,14,ink)}
    </>,ease(t,0,0.55),3)}
    {layer(493+234*write-352*ease(t,1.7,0.4)+273*underline+85*lift,
      -152+326*ease(t,1.7,0.4)+18*underline-36*lift,300,310,pen(0,0),ease(t,0.35),-9*lift)}
    {layer(196,268,98,98,sparkle(0,0,98),ease(t,3.35))}
    {layer(271,216,44,44,sparkle(0,0,44),ease(t,3.55))}
  </>;
}

const connections = art('connections',300,354);
const translation = art('translation',90,90);
function Flow(t: number) {
  const route = ease(t,0.65,0.85);
  return <>
    {layer(370,147,300,354,connections(0,0),route)}
    {layer(112,169,295,310,<>
      {card(295,310)}{coast(30,30,235)}
      {bar(30,179,230,16,ink)}{bar(30,217,177,14,mist)}{bar(30,254,202,14,mist)}
      {bar(281,139,32,32,ink)}
    </>,ease(t,0))}
    {[0,1,2].map(i => {
      const done = ease(t,2.2+i*0.64);
      return layer(659,84+i*169,338,142,<>
        {card(338,142)}
        {i===0 ? type(37,32,68) : i===1 ? translation(22,23,96) : coast(24,39,128)}
        {bar(165,51,124,13,ink)}{bar(165,81,92,12,mist)}
        {layer(293,-15,68,68,check(0,0,68),done)}
      </>,ease(t,1.12+i*0.27));
    })}
  </>;
}

const heart = art('heart',80,80);
const avatar = (x: number, y: number, color: string) => <>
  {bar(x,y,50,50,color)}{bar(x+68,y+3,119,15,ink)}{bar(x+68,y+32,75,11,mist)}
</>;
function Review(t: number) {
  const first = ease(t,0.36,1), second = ease(t,1.42,1);
  return <>
    {layer(128,110,438,420,<>
      {card(438,420)}{avatar(38,32,gold)}
      {bar(38,117,352*first,13,ink)}{bar(38,151,218*first,13,mist)}
      {coast(38,201)}
      {layer(360,-26,96,96,check(0,0,96),ease(t,2.53))}
    </>,ease(t,0),-4)}
    {layer(605,67,408,506,<>
      {card(408,506)}{avatar(26,28,sea)}
      {coast(24,102)}
      {heart(24,304,45)}
      {bar(26,368,346*second,13,ink)}{bar(26,405,320*second,13,mist)}
      {bar(26,442,214*second,13,mist)}
      {layer(335,-20,96,96,check(0,0,96),ease(t,3.18))}
    </>,ease(t,0.86),4)}
  </>;
}

const reply = art('reply',90,90);
function Insights(t: number) {
  return <>
    {layer(202,111,726,419,<>
      {card(726,419)}{coast(36,29,152)}
      {bar(213,42,248,20,ink)}{bar(213,82,179,13,mist)}
      {[162,225,288,351].map(y => bar(43,y,638,3,'#E1EAE9'))}
      {[68,91,76,137,106,145,177,190,231].map((h,i) => {
        const height = h*ease(t,0.5+0.21*i,0.75);
        return bar(58+i*70,355-height,46,height,i===8 ? coral : i>5 ? sea : '#83C3C1',11);
      })}
    </>,ease(t,0))}
    {layer(816,52,130,130,<>{bar(0,0,130,130,'#FFE9D7')}{heart(25,25)}</>,ease(t,2.32),8)}
    {layer(130,369,140,140,<>{bar(0,0,140,140,'#DCF3E6')}{reply(25,25)}</>,ease(t,2.8),-8)}
    {layer(966,210,77,77,sparkle(0,0,77),ease(t,3.2))}
    {layer(1027,163,42,42,sparkle(0,0,42),ease(t,3.4))}
  </>;
}

function scene(draw: (t: number) => React.ReactNode) {
  return function Page() {
    const t = useCurrentFrame()/fps;
    return <AbsoluteFill>{background(0,0)}{draw(t)}</AbsoluteFill>;
  };
}
registerRoot(() => <>
  {Object.entries({Draft, Flow, Review, Insights}).map(([id, draw]) =>
    <Composition key={id} id={id} component={scene(draw)} width={1152} height={648}
      fps={fps} durationInFrames={fps*5}/>)}
</>);
