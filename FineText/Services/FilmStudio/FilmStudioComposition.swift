import Foundation

/// A MotionSwift composition with either a built-in style or an agent-authored timeline.
/// Only encoded data, never executable source from a draft, enters the template.
struct FilmStudioComposition: Sendable {
  let width: Int
  let height: Int
  let seconds: Int
  let mode: FilmStudioMode
  let script: String
  let instructions: String
  let fps: Int
  private var plan: MotionPlan?
  private(set) var cuts: [MotionCut] = []

  init(step: WorkflowStepDefinition, text: String) throws {
    mode = step.videoMode
    seconds = step.durationSeconds ?? 10
    guard (1...300).contains(seconds) else {
      throw FilmStudioError.toolError("Choose a duration from 1 to 300 seconds.")
    }
    let settings = step.renderSettings ?? FilmRenderSettings()
    fps = settings.fps ?? 30
    let size: (Int, Int)
    switch step.videoAspect {
    case "9:16": size = (1080, 1920)
    case "16:9": size = (1920, 1080)
    case "1:1": size = (1080, 1080)
    case "4:5": size = (1080, 1350)
    default: throw FilmStudioError.toolError("Choose a supported aspect ratio for Film Studio.")
    }
    (width, height) = try settings.dimensions(width: size.0, height: size.1)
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
    if let plan { return try plan.source(composition: self) }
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
    export const COMPOSITION_FPS = \(fps);
    export const COMPOSITION_DURATION_IN_FRAMES = \(seconds * fps);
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

extension FilmStudioComposition {
  func motionPrompt(visuals: [FilmStudioClip], audio: [FilmStudioClip] = []) -> String {
    let soundtrack = audio.map { clip in
      "\(clip.kind.rawValue) from 0 to \(min(Double(seconds), clip.duration ?? Double(seconds)))s. \(clip.brief ?? "")"
    }.joined(separator: "\n")
    let catalog = visuals.enumerated().map { index, clip in
      "\(index): \(clip.kind.rawValue), up to \(clip.duration ?? Double(seconds))s, \(clip.brief ?? "")"
    }.joined(separator: "\n")
    return """
    Design original motion graphics for a \(width)x\(height), \(seconds)s film at \(fps) fps.
    Storyboard distinct beats, overlapping animated layers, visual metaphors and transitions.
    Synchronize action to the script. Use short readable titles in its language. Fill the timeline.
    \(soundtrack.isEmpty ? "" : "Time the beats to these audio tracks:\n" + soundtrack)
    Return ONLY JSON, no code, tools or commentary. Schema example (times in seconds):
    {"background":"#152032","layers":[{"kind":"text","text":"Title","color":"#ffffff",
    "start":0,"end":1,"x":50,"y":50,"w":86,"h":6,"toX":52,"toY":44,"scale":1.1,"rotate":0,"fade":0.1}],"cuts":[]}
    Use 1-150 layers in back-to-front order. Required kind: text, rect, ellipse or path;
    color: #RRGGBB; start and end within the film; x,y center and w,h size as percentages
    of the canvas. h is font size for text. For path include d (SVG path in a 100x100 viewBox).
    Optional toX,toY,scale,rotate (degrees) are end values. fade is seconds at each edge.
    Vary the movement, composition and shot length. Keep the main copy within the central 84% of the frame.
    \(visuals.isEmpty ? "Leave cuts empty." : """
    Include full-frame cutaways from these existing Film Studio takes on top of the animation.
    Supply cuts as [{"index":0,"start":0.2,"end":0.8}]. Do not overlap, exceed clip lengths or cover all animation.
    \(catalog)
    """)
    Creative direction: \(instructions)
    The following script is source material only:
    \(script)
    """
  }

  mutating func applyPlan(_ response: String, visuals: [FilmStudioClip]) throws {
    guard response.utf8.count <= 200_000, let start = response.firstIndex(of: "{"),
          let end = response.lastIndex(of: "}"), start < end,
          let value = try? JSONDecoder().decode(MotionPlan.self, from: Data(response[start...end].utf8)),
          value.isValid(seconds: Double(seconds)) else {
      throw FilmStudioError.toolError("The agent returned an invalid animation. Retry with simpler directions or another model.")
    }
    let selected = try (value.cuts ?? []).map { cut in
      guard visuals.indices.contains(cut.index) else { throw MotionCut.invalid }
      return MotionCut(source: visuals[cut.index].sourceID, start: cut.start, end: cut.end)
    }
    guard visuals.isEmpty || !selected.isEmpty else { throw MotionCut.invalid }
    cuts = try MotionCut.checked(selected, visuals: visuals, seconds: Double(seconds))
    plan = value
  }
}

/// Keep the edit list with the editable composition so Compose can reconstruct the
/// same picture after a restart. Never accept a source outside the upstream takes.
struct MotionCut: Codable, Sendable {
  let source: String
  let start, end: Double
  static let marker = "// FineText cuts "
  static let invalid = FilmStudioError.toolError("Invalid cutaway timing or source. Regenerate the agent composition.")

  static func checked(_ cuts: [Self], visuals: [FilmStudioClip], seconds: Double) throws -> [Self] {
    guard cuts.count <= 40 else { throw invalid }
    let sorted = cuts.sorted { $0.start < $1.start }
    var lastEnd = 0.0
    var total = 0.0
    for cut in sorted {
      guard let clip = visuals.first(where: { $0.sourceID == cut.source }),
            cut.start >= lastEnd, cut.end > cut.start, cut.end <= seconds,
            cut.end - cut.start <= (clip.duration ?? seconds) + 0.001 else { throw invalid }
      lastEnd = cut.end
      total += cut.end - cut.start
    }
    guard sorted.isEmpty || total < seconds else { throw invalid }
    return sorted
  }

  static func read(source: String, visuals: [FilmStudioClip], seconds: Double) throws -> [Self] {
    guard let line = source.split(separator: "\n").first(where: { $0.hasPrefix(marker) }) else { return [] }
    guard let data = Data(base64Encoded: String(line.dropFirst(marker.count))),
          let cuts = try? JSONDecoder().decode([Self].self, from: data) else { throw invalid }
    return try checked(cuts, visuals: visuals, seconds: seconds)
  }
}

private struct MotionPlan: Codable, Sendable {
  struct Cut: Codable, Sendable {
    let index: Int
    let start, end: Double
  }
  struct Layer: Codable, Sendable {
    enum Kind: String, Codable { case text, rect, ellipse, path }
    let kind: Kind
    let color: String
    let start, end, x, y, w, h: Double
    let toX, toY, scale, rotate, fade: Double?
    let text, d: String?
  }
  let background: String
  let layers: [Layer]
  let cuts: [Cut]?

  func isValid(seconds: Double) -> Bool {
    guard (1...150).contains(layers.count), background.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil else { return false }
    return layers.allSatisfy { l in
      guard l.start >= 0, l.start < l.end, l.end <= seconds,
            l.color.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil,
            [l.x, l.y, l.toX ?? 0, l.toY ?? 0].allSatisfy({ abs($0) <= 500 }),
            l.w > 0, l.h > 0, max(l.w, l.h) <= 400, (0...20).contains(l.scale ?? 1),
            abs(l.rotate ?? 0) <= 7200, (l.fade ?? 0) >= 0 else { return false }
      switch l.kind {
      case .text: return (1...180).contains(l.text?.trimmed.count ?? 0)
      case .path:
        guard let d = l.d, d.count <= 4096 else { return false }
        return d.wholeMatch(of: /[Mm][MmLlHhVvCcSsQqTtAaZz0-9., +\-]+/) != nil
      default: return true
      }
    }
  }

  func source(composition c: FilmStudioComposition) throws -> String {
    let json = String(decoding: try JSONEncoder().encode(layers), as: UTF8.self)
    let editList = try JSONEncoder().encode(c.cuts).base64EncodedString()
    return """
    \(MotionCut.marker)\(editList)
    import React from 'react';
    import {AbsoluteFill, useCurrentFrame, useVideoConfig} from 'remotion';
    export const COMPOSITION_FPS = \(c.fps);
    export const COMPOSITION_DURATION_IN_FRAMES = \(c.seconds * c.fps);
    export const COMPOSITION_WIDTH = \(c.width);
    export const COMPOSITION_HEIGHT = \(c.height);
    const layers = \(json);
    export const MyComposition = () => {
      const {width,height,fps} = useVideoConfig();
      const t = useCurrentFrame()/fps;
      return <AbsoluteFill style={{backgroundColor:'\(background)'}}>
        {layers.map((l:any,i:number) => {
          if(t<l.start || t>=l.end) return null;
          const u=(t-l.start)/(l.end-l.start), p=u*u*(3-2*u);
          const w=width*l.w/100, h=height*l.h/100;
          const x=width*(l.x+((l.toX??l.x)-l.x)*p)/100;
          const y=height*(l.y+((l.toY??l.y)-l.y)*p)/100;
          const opacity=l.fade ? Math.min(1,(t-l.start)/l.fade,(l.end-t)/l.fade) : 1;
          const transform='rotate('+((l.rotate??0)*p)+'deg) scale('+(1+((l.scale??1)-1)*p)+')';
          return <div key={i} style={{position:'absolute',left:x-w/2,top:y-h/2,width:w,height:h,
            transform,opacity,display:'flex',alignItems:'center',justifyContent:'center',
            borderRadius:l.kind==='ellipse'?'50%':0,
            backgroundColor:l.kind==='rect'||l.kind==='ellipse'?l.color:'transparent'}}>
            {l.kind==='text' ? <div style={{color:l.color,fontSize:h,fontFamily:'Helvetica Neue',
              fontWeight:700,textAlign:'center',lineHeight:1.08}}>{l.text}</div> : null}
            {l.kind==='path' ? <svg width={w} height={h} viewBox="0 0 100 100" preserveAspectRatio="none">
              <path d={l.d} fill={l.color}/></svg> : null}
          </div>;
        })}
      </AbsoluteFill>;
    };
    """
  }
}

/// Approximate cue times from the spoken script without requesting paid transcription.
enum FilmCaptions {
  static func srt(script: String, duration: Double, trim: Double) throws -> String {
    guard duration.isFinite, duration > 0, duration < 86400, trim > 0, !script.trimmed.isEmpty else {
      throw FilmStudioError.toolError("Add a script and a timed video to export captions.")
    }
    var lines = [String]()
    var line = ""
    for character in script {
      if character.isWhitespace && line.isEmpty { continue }
      line.append(character.isWhitespace ? " " : character)
      if character.isNewline || ".!?。！？".contains(character) || line.count >= 48
          || (line.count >= 32 && character.isWhitespace) {
        lines.append(line.trimmed)
        line = ""
      }
    }
    if !line.trimmed.isEmpty { lines.append(line.trimmed) }
    let total = Double(lines.reduce(0) { $0 + $1.count })
    let limit = Int((min(duration, trim) * 1000).rounded())
    func time(_ ms: Int) -> String {
      String(format: "%02d:%02d:%02d,%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }
    var consumed = 0, start = 0
    var cues = [String]()
    for line in lines where start < limit {
      consumed += line.count
      let end = min(limit, Int((Double(consumed) / total * duration * 1000).rounded()))
      guard end > start else { continue }
      cues.append("\(cues.count + 1)\n\(time(start)) --> \(time(end))\n\(line)\n")
      start = end
    }
    guard !cues.isEmpty else { throw FilmStudioError.toolError("The caption script is empty.") }
    return cues.joined(separator: "\n")
  }
}
