import Foundation

/// MotionSwift compiles the same editable Composition.tsx for all three styles.
/// Only encoded data, never executable source from a draft, enters the template.
struct FilmStudioComposition: Sendable {
  let width: Int
  let height: Int
  let seconds: Int
  let mode: FilmStudioMode
  let script: String
  let instructions: String
  static let fps = 30

  init(step: WorkflowStepDefinition, text: String) throws {
    mode = step.videoMode
    seconds = step.durationSeconds ?? 10
    guard (1...300).contains(seconds) else {
      throw FilmStudioError.toolError("Choose a duration from 1 to 300 seconds.")
    }
    switch step.videoAspect {
    case "9:16": (width, height) = (1080, 1920)
    case "16:9": (width, height) = (1920, 1080)
    case "1:1": (width, height) = (1080, 1080)
    case "4:5": (width, height) = (1080, 1350)
    default: throw FilmStudioError.toolError("Choose a supported aspect ratio for Film Studio.")
    }
    instructions = step.instructions.trimmed
    script = text.trimmed.isEmpty ? instructions : text.trimmed
    guard !script.isEmpty else { throw FilmStudioError.toolError("Add text to the draft or video step.") }
  }

  private var titles: [String] {
    var pages = [String]()
    var line = ""
    for word in script.split(whereSeparator: { $0.isWhitespace }) {
      if !line.isEmpty && line.count + word.count > 30 {
        pages.append(line)
        line = ""
      }
      var rest = word
      while rest.count > 30 {
        pages.append(String(rest.prefix(30)))
        rest = rest.dropFirst(30)
      }
      line += (line.isEmpty ? "" : " ") + rest
      if let end = line.last, ".!?。！？".contains(end) {
        pages.append(line)
        line = ""
      }
    }
    if !line.isEmpty { pages.append(line) }
    return Array(pages.prefix(max(1, seconds / 2)))
  }

  func source() throws -> String {
    let copy = String(decoding: try JSONEncoder().encode(titles), as: UTF8.self)
    let directions = (instructions + " " + script).lowercased()
    let cameraDistance = max(6.0, 5.0 * Double(height) / Double(width)) + (mode == .combined ? 1 : 0)
    let accent = directions.firstMatch(of: /#[0-9a-f]{6}/).map { String($0.output) } ?? "#65e5c2"
    let speed = directions.contains("slow") ? 0.5 : directions.contains("fast") ? 2.0 : 1.0
    let object = directions.contains("cube") ? "<boxGeometry args={[1.7,1.7,1.7]}/>" :
      directions.contains("sphere") ? "<sphereGeometry args={[1.1,48,32]}/>" : "<icosahedronGeometry args={[1.3,0]}/>"
    let scene = """
        <ThreeCanvas width={width} height={height} camera={{position:[0,0,\(cameraDistance)], fov:45}}>
          <ambientLight intensity={0.55}/>
          <directionalLight position={[4,5,6]} intensity={2.4}/>
          <pointLight position={[-3,-1,2]} intensity={22} color="#809aff"/>
          <group position={[0,\(mode == .combined ? cameraDistance * 0.13 : 0),0]} rotation={[0.3+t*0.42,t,0.2]}>
            <mesh>
              \(object)
              <meshStandardMaterial color={accent} metalness={0.35} roughness={0.32}/>
            </mesh>
            {[0,1,2].map(i => <mesh key={i} rotation={[i*0.98,t*0.35+i,0]}>
              <torusGeometry args={[1.58+i*0.09,0.023,10,96]}/>
              <meshStandardMaterial color={i===1 ? accent : '#e4ebff'}/>
            </mesh>)}
          </group>
        </ThreeCanvas>
    """
    let typography = """
        <div style={{position:'absolute',left:width*0.08,width:width*0.84,top:height*\(mode == .combined ? 0.68 : 0.32),
          opacity:enter,transform:'translateY('+(1-enter)*48+'px)'}}>
          <div style={{height:8,width:Math.round(width*0.15*enter),backgroundColor:accent,marginBottom:32}}/>
          <div style={{fontSize:Math.min(width*0.076,height*\(mode == .combined ? 0.074 : 0.115)),
            fontFamily:'Helvetica Neue',fontWeight:700,color:'#f4f8ff',lineHeight:1.08}}>{titles[index]}</div>
        </div>
        <div style={{position:'absolute',left:0,bottom:0,height:8,width:width*progress,backgroundColor:accent}}/>
    """
    return """
    import React from 'react';
    import {AbsoluteFill, useCurrentFrame, useVideoConfig} from 'remotion';
    \(mode == .remotion ? "" : "import {ThreeCanvas} from '@remotion/three';")
    export const COMPOSITION_FPS = \(Self.fps);
    export const COMPOSITION_DURATION_IN_FRAMES = \(seconds * Self.fps);
    export const COMPOSITION_WIDTH = \(width);
    export const COMPOSITION_HEIGHT = \(height);
    export const MyComposition = () => {
      const frame = useCurrentFrame();
      const {width,height,fps,durationInFrames} = useVideoConfig();
      const t = frame/fps*\(speed);
      const progress = frame/durationInFrames;
      const titles = \(copy);
      const index = Math.floor(progress*titles.length);
      const phase = progress*titles.length-index;
      const enter = 1-Math.pow(1-Math.min(1,phase*6+0.04),3);
      const accent = '\(accent)';
      return <AbsoluteFill style={{background:'linear-gradient(135deg,#192950,#080e1c)'}}>
        \(mode == .remotion ? """
        {[0,1,2,3,4].map(i => <div key={i} style={{position:'absolute',width:height*0.75,height:height*0.75,
          borderRadius:height,border:'5px solid '+accent,opacity:0.22-i*0.034,
          left:width*0.7+Math.sin(t+i*0.25)*90,top:-height*0.28+i*48}}/>)}
        """ : scene)
        \(mode == .threeD ? "" : typography)
      </AbsoluteFill>;
    };
    """
  }
}
