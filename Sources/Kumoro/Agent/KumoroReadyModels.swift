import Foundation

/// Ready-made 3D scenes, checked by eye, so the two most asked-for models are right every time. The teacher only says how
/// to look at them, step by step.
///
/// The engine: one cylinder, crank turning twice per cycle, cams once, and valve timing with a normal overlap. Left out:
/// the timing chain, cooling and oil. The heart is seen from the front, so its right side is on the left. Simplified: the
/// valves have two plain leaves, the wall between the ventricles is two walls side by side, and small vessels are missing.
struct KumoroReadyModel {
    let name: String
    let words: String
    /// What the teacher needs to know to point at it.
    let guide: String
    let json: String

    static let all = [
        KumoroReadyModel(name: "engine", words: #"\b(?:combustion|petrol|gasoline|diesel|four[- ]?stroke|4[- ]?stroke|piston|(?<!electric )car|motorbike|motorcycle) engines?\b|\bengines?\b.*\b(?:pistons?|strokes?|cylinders?|crankshaft)\b|^\W*(?:please |can you |could you )?(?:explain|show me|teach me|how does|how do)?\W*(?:how )?(?:an? |the )?engines?\W*(?:works?)?\W*(?:in 3d)?\W*$"#,
                          guide: "Parts: intake-valve, exhaust-valve, piston, rod, crank, cylinder, head, plug, spark, intake-cam, exhaust-cam, crankcase. One cycle: intake 0 to 0.25, compression 0.25 to 0.5, power 0.5 to 0.75, exhaust 0.75 to 1.",
                          json: engine),
        KumoroReadyModel(name: "heart", words: #"\bhuman hearts?\b(?! (?:rate|attack))|\bhow (?:does |do )?(?:the |a |my |your |our )?hearts? (?:works?|beats?|pumps?|functions?)\b|\b(?:show|explain|teach)(?: me)? (?:about )?(?:the |a )?heart(?: works?)?\W*(?:in 3d|to me|please)?\W*$|\bheart(?:'s)? (?:valves?|chambers?|anatomy)\b"#,
                          guide: "Parts: right-atrium, tricuspid-valve, right-ventricle, pulmonary-valve, pulmonary-artery, pulmonary-vein-3, left-atrium, mitral-valve, left-ventricle, aortic-valve, aorta, upper-vena-cava, lower-vena-cava. One beat: the ventricles squeeze 0.15 to 0.5, and fill 0.5 to 1. The body's right side is on the left of the picture.",
                          json: heart),
    ]

    static func named(_ name: String) -> KumoroModelScene? {
        guard let hit = all.first(where: { $0.name == name.lowercased() }) else { return nil }
        return try? KumoroModelReader.scene(hit.json, ready: { _ in nil })
    }

    static func fitting(_ goal: String) -> KumoroReadyModel? {
        all.first { goal.range(of: $0.words, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    private static let engine = #"""
{"title":"Four-stroke engine","cycle":6,"parts":[
{"id":"crankcase","shape":"tube","r":1.98,"hole":1.82,"h":2,"turn":[90,0,0],"mat":"metal","color":"#c3cad2","cut":"z>0","apart":[0,-1.6,-1.6]},
{"id":"case-back","shape":"cylinder","r":1.9,"h":0.12,"at":[0,0,-0.96],"turn":[90,0,0],"mat":"metal","color":"#c3cad2","apart":[0,-1.6,-1.6]},
{"id":"cylinder","shape":"tube","r":1.3,"hole":1.03,"h":3.5,"at":[0,3.75,0],"mat":"metal","color":"#c3cad2","cut":"z>0","label":"Cylinder","tag":[1.15,-0.9,0],"apart":[-3.2,0,0]},
{"id":"head","shape":"box","size":[3,1.4,2.7],"at":[0,6.2,0],"mat":"metal","color":"#c3cad2","cut":"z>0","label":"Cylinder head","tag":[-1.3,-0.45,0],"apart":[0,1.9,0]},
{"id":"intake-valve","shape":"group","at":[-0.52,5.5,0],"label":"Intake valve","apart":[-0.624,1,0],"tag":[0,1.2,0]},
{"id":"intake-poppet","in":"intake-valve","shape":"lathe","profile":[[0,-0.04],[0.36,-0.04],[0.36,0.02],[0.12,0.16],[0.055,0.4],[0.055,2.22],[0,2.22]],"mat":"metal","color":"#6f9fd8"},
{"id":"intake-cap","in":"intake-valve","shape":"cylinder","r":0.22,"h":0.06,"at":[0,2.12,0],"mat":"metal","color":"#5b6470"},
{"id":"intake-spring","shape":"pipe","path":[[-0.35,6.93,0],[-0.4,6.951,0.12],[-0.52,6.973,0.17],[-0.64,6.994,0.12],[-0.69,7.015,0],[-0.64,7.036,-0.12],[-0.52,7.058,-0.17],[-0.4,7.079,-0.12],[-0.35,7.1,-0],[-0.4,7.122,0.12],[-0.52,7.143,0.17],[-0.64,7.164,0.12],[-0.69,7.185,0],[-0.64,7.207,-0.12],[-0.52,7.228,-0.17],[-0.4,7.249,-0.12],[-0.35,7.271,-0],[-0.4,7.292,0.12],[-0.52,7.313,0.17],[-0.64,7.335,0.12],[-0.69,7.356,0],[-0.64,7.377,-0.12],[-0.52,7.398,-0.17],[-0.4,7.42,-0.12],[-0.35,7.441,-0],[-0.4,7.462,0.12],[-0.52,7.484,0.17],[-0.64,7.505,0.12],[-0.69,7.526,0],[-0.64,7.547,-0.12],[-0.52,7.569,-0.17],[-0.4,7.59,-0.12]],"r":0.03,"mat":"metal","color":"#5b6470","apart":[-0.624,1.4,0]},
{"id":"intake-port","shape":"pipe","path":[[-2.7,6.5,0],[-1.248,6.4,0],[-0.65,6.1,0],[-0.52,5.5,0]],"r":0.33,"hole":0.27,"mat":"metal","color":"#6f9fd8","cut":"z>0","apart":[0,1.9,0]},
{"id":"intake-cam","shape":"group","at":[-0.52,8,0],"apart":[-0.728,2.6,0],"label":"Camshaft"},
{"id":"intake-lobe","in":"intake-cam","shape":"plate","outline":[[0.397,-0.398],[0.457,-0.396],[0.505,-0.36],[0.523,-0.303],[0.506,-0.246],[0.231,0.158],[0.132,0.247],[0.003,0.28],[-0.127,0.25],[-0.228,0.163],[-0.277,0.039],[-0.264,-0.094],[-0.19,-0.205],[-0.074,-0.27]],"h":0.34,"mat":"metal","color":"#9aa5b1"},
{"id":"intake-shaft","in":"intake-cam","shape":"cylinder","r":0.13,"h":2.4,"turn":[90,0,0],"mat":"metal","color":"#5b6470"},
{"id":"exhaust-valve","shape":"group","at":[0.52,5.5,0],"label":"Exhaust valve","apart":[0.624,1,0],"tag":[0,1.2,0]},
{"id":"exhaust-poppet","in":"exhaust-valve","shape":"lathe","profile":[[0,-0.04],[0.36,-0.04],[0.36,0.02],[0.12,0.16],[0.055,0.4],[0.055,2.22],[0,2.22]],"mat":"metal","color":"#c98a6b"},
{"id":"exhaust-cap","in":"exhaust-valve","shape":"cylinder","r":0.22,"h":0.06,"at":[0,2.12,0],"mat":"metal","color":"#5b6470"},
{"id":"exhaust-spring","shape":"pipe","path":[[0.69,6.93,0],[0.64,6.951,0.12],[0.52,6.973,0.17],[0.4,6.994,0.12],[0.35,7.015,0],[0.4,7.036,-0.12],[0.52,7.058,-0.17],[0.64,7.079,-0.12],[0.69,7.1,-0],[0.64,7.122,0.12],[0.52,7.143,0.17],[0.4,7.164,0.12],[0.35,7.185,0],[0.4,7.207,-0.12],[0.52,7.228,-0.17],[0.64,7.249,-0.12],[0.69,7.271,-0],[0.64,7.292,0.12],[0.52,7.313,0.17],[0.4,7.335,0.12],[0.35,7.356,0],[0.4,7.377,-0.12],[0.52,7.398,-0.17],[0.64,7.42,-0.12],[0.69,7.441,-0],[0.64,7.462,0.12],[0.52,7.484,0.17],[0.4,7.505,0.12],[0.35,7.526,0],[0.4,7.547,-0.12],[0.52,7.569,-0.17],[0.64,7.59,-0.12]],"r":0.03,"mat":"metal","color":"#5b6470","apart":[0.624,1.4,0]},
{"id":"exhaust-port","shape":"pipe","path":[[2.7,6.5,0],[1.248,6.4,0],[0.65,6.1,0],[0.52,5.5,0]],"r":0.33,"hole":0.27,"mat":"metal","color":"#c98a6b","cut":"z>0","apart":[0,1.9,0]},
{"id":"exhaust-cam","shape":"group","at":[0.52,8,0],"apart":[0.728,2.6,0]},
{"id":"exhaust-lobe","in":"exhaust-cam","shape":"plate","outline":[[-0.506,-0.246],[-0.523,-0.303],[-0.505,-0.36],[-0.457,-0.396],[-0.397,-0.398],[0.074,-0.27],[0.19,-0.205],[0.264,-0.094],[0.277,0.039],[0.228,0.163],[0.127,0.25],[-0.003,0.28],[-0.132,0.247],[-0.231,0.158]],"h":0.34,"mat":"metal","color":"#9aa5b1"},
{"id":"exhaust-shaft","in":"exhaust-cam","shape":"cylinder","r":0.13,"h":2.4,"turn":[90,0,0],"mat":"metal","color":"#5b6470"},
{"id":"crank","shape":"group","label":"Crankshaft","tag":[0,-1,0.6],"apart":[0,-1.6,0]},
{"id":"journal-front","in":"crank","shape":"cylinder","r":0.34,"h":0.9,"at":[0,0,1.05],"turn":[90,0,0],"mat":"metal","color":"#9aa5b1"},
{"id":"journal-back","in":"crank","shape":"cylinder","r":0.34,"h":0.9,"at":[0,0,-1.05],"turn":[90,0,0],"mat":"metal","color":"#9aa5b1"},
{"id":"web-front","in":"crank","shape":"plate","outline":[[0.42,1],[0.364,1.21],[0.21,1.364],[0,1.42],[-0.21,1.364],[-0.364,1.21],[-0.42,1],[-1.41,-0.513],[-1.244,-0.839],[-1.004,-1.115],[-0.704,-1.324],[-0.363,-1.455],[-0,-1.5],[0.363,-1.455],[0.704,-1.324],[1.004,-1.115],[1.244,-0.839],[1.41,-0.513]],"h":0.26,"at":[0,0,0.48],"mat":"metal","color":"#9aa5b1"},
{"id":"web-back","in":"crank","shape":"plate","outline":[[0.42,1],[0.364,1.21],[0.21,1.364],[0,1.42],[-0.21,1.364],[-0.364,1.21],[-0.42,1],[-1.41,-0.513],[-1.244,-0.839],[-1.004,-1.115],[-0.704,-1.324],[-0.363,-1.455],[-0,-1.5],[0.363,-1.455],[0.704,-1.324],[1.004,-1.115],[1.244,-0.839],[1.41,-0.513]],"h":0.26,"at":[0,0,-0.48],"mat":"metal","color":"#9aa5b1"},
{"id":"crankpin","in":"crank","shape":"cylinder","r":0.285,"h":0.72,"at":[0,1,0],"turn":[90,0,0],"mat":"metal","color":"#5b6470"},
{"id":"rod","shape":"group","label":"Connecting rod","tag":[0,2.7,0.12],"apart":[0,-0.3,0]},
{"id":"rod-big-end","in":"rod","shape":"tube","r":0.52,"hole":0.3,"h":0.5,"at":[0,1,0],"turn":[90,0,0],"mat":"metal","color":"#7f8a97"},
{"id":"rod-shank","in":"rod","shape":"box","size":[0.34,2.62,0.24],"at":[0,2.78,0],"round":0.08,"mat":"metal","color":"#7f8a97"},
{"id":"rod-small-end","in":"rod","shape":"tube","r":0.33,"hole":0.17,"h":0.4,"at":[0,4.4,0],"turn":[90,0,0],"mat":"metal","color":"#7f8a97"},
{"id":"piston","shape":"group","at":[0,4.4,0],"label":"Piston","tag":[0.75,0.62,0],"apart":[0,0.9,0]},
{"id":"piston-body","in":"piston","shape":"lathe","profile":[[0,0.3],[0.8,0.2],[0.8,-0.55],[1,-0.55],[1,0.18],[0.88,0.18],[0.88,0.26],[1,0.26],[1,0.34],[0.88,0.34],[0.88,0.42000000000000004],[1,0.42000000000000004],[1,0.5],[0.88,0.5],[0.88,0.58],[1,0.58],[1,0.75],[0,0.75]],"mat":"metal","color":"#d3a24c","cut":"z>0"},
{"id":"ring-top","in":"piston","shape":"tube","r":1.02,"hole":0.89,"h":0.07,"at":[0,0.54,0],"mat":"metal","color":"#5b6470","cut":"z>0"},
{"id":"ring-middle","in":"piston","shape":"tube","r":1.02,"hole":0.89,"h":0.07,"at":[0,0.38,0],"mat":"metal","color":"#5b6470","cut":"z>0"},
{"id":"ring-oil","in":"piston","shape":"tube","r":1.02,"hole":0.89,"h":0.07,"at":[0,0.22,0],"mat":"metal","color":"#5b6470","cut":"z>0"},
{"id":"wrist-pin","in":"piston","shape":"cylinder","r":0.16,"h":1.62,"turn":[90,0,0],"mat":"metal","color":"#5b6470","cut":"z>0.24"},
{"id":"plug","shape":"lathe","at":[0,5.4,0],"profile":[[0,0],[0.05,0],[0.05,0.12],[0.12,0.12],[0.12,1.1],[0.2,1.1],[0.2,1.35],[0.12,1.4],[0.1,1.85],[0,1.85]],"mat":"plastic","color":"#f1f3f5","label":"Spark plug","tag":[0,1.7,0],"apart":[0,2.9,0]},
{"id":"spark","shape":"blob","at":[0,5.36,0.06],"balls":[[0,0,0,0.09],[0.08,-0.05,0,0.05],[-0.08,-0.05,0,0.05],[0,-0.12,0,0.05]],"color":"#ffd43b","apart":[0,2.9,0]},
{"id":"gas","shape":"group","at":[0,5.5,0],"apart":[0,1.9,0]},
{"id":"charge","in":"gas","shape":"cylinder","r":1,"h":2.35,"at":[0,-1.179,0],"mat":"glass","color":"#4dabf7","alpha":0.36,"cut":"z>0"},
{"id":"burning","in":"gas","shape":"cylinder","r":1,"h":2.35,"at":[0,-1.179,0],"mat":"glass","color":"#ff6b1a","alpha":0.55,"cut":"z>0"},
{"id":"burnt","in":"gas","shape":"cylinder","r":1,"h":2.35,"at":[0,-1.179,0],"mat":"glass","color":"#868e96","alpha":0.5,"cut":"z>0"},
{"id":"air-in","shape":"flow","path":[[-2.6,6.5,0],[-1.25,6.4,0],[-0.65,6.1,0],[-0.62,5.35,0.1],[-0.5,4.6,0.2]],"r":0.075,"count":9,"during":[0,0.27],"color":"#1c7ed6","apart":[0,1.9,0]},
{"id":"gas-out","shape":"flow","path":[[0.5,4.6,0.2],[0.62,5.35,0.1],[0.65,6.1,0],[1.25,6.4,0],[2.6,6.5,0]],"r":0.075,"count":9,"during":[0.74,1],"color":"#6b5a52","apart":[0,1.9,0]}
],"motion":[
{"crank":"crank","rod":"rod","piston":"piston","throw":1,"length":3.4,"turns":2},
{"part":"intake-valve","slide":[0,-1,0],"keys":[[0.0403,0.2183],[0.075,0.2812],[0.1125,0.3246],[0.1514,0.34],[0.1903,0.3246],[0.2278,0.2812],[0.2625,0.2183],[0.3042,0.1183],[0.3424,0.0085],[0.3465,0],[0.9563,0],[0.9604,0.0085],[0.9986,0.1183]]},
{"part":"intake-spring","grow":[0,1,0],"about":[-0.52,6.93,0],"keys":[[0.0403,-0.3308],[0.075,-0.4261],[0.1125,-0.4917],[0.1514,-0.5152],[0.1903,-0.4917],[0.2278,-0.4261],[0.2625,-0.3308],[0.3042,-0.1792],[0.3424,-0.0129],[0.3465,-0],[0.9563,-0],[0.9604,-0.0129],[0.9986,-0.1792]]},
{"part":"intake-cam","spin":[0,0,-1],"turns":1},
{"part":"exhaust-valve","slide":[0,-1,0],"keys":[[0.0014,0.1183],[0.0396,0.0085],[0.0437,0],[0.6535,0],[0.6576,0.0085],[0.6958,0.1183],[0.7375,0.2183],[0.7722,0.2812],[0.8097,0.3246],[0.8486,0.34],[0.8875,0.3246],[0.925,0.2812],[0.9597,0.2183]]},
{"part":"exhaust-spring","grow":[0,1,0],"about":[0.52,6.93,0],"keys":[[0.0014,-0.1792],[0.0396,-0.0129],[0.0437,-0],[0.6535,-0],[0.6576,-0.0129],[0.6958,-0.1792],[0.7375,-0.3308],[0.7722,-0.4261],[0.8097,-0.4917],[0.8486,-0.5152],[0.8875,-0.4917],[0.925,-0.4261],[0.9597,-0.3308]]},
{"part":"exhaust-cam","spin":[0,0,-1],"turns":1},
{"part":"gas","grow":[0,1,0],"keys":[[0,-0.8511],[0.0417,-0.7783],[0.0833,-0.5906],[0.125,-0.3615],[0.1667,-0.165],[0.2083,-0.0413],[0.25,0],[0.2917,-0.0413],[0.3333,-0.165],[0.375,-0.3615],[0.4167,-0.5906],[0.4583,-0.7783],[0.5,-0.8511],[0.5417,-0.7783],[0.5833,-0.5906],[0.625,-0.3615],[0.6667,-0.165],[0.7083,-0.0413],[0.75,0],[0.7917,-0.0413],[0.8333,-0.165],[0.875,-0.3615],[0.9167,-0.5906],[0.9583,-0.7783]]},
{"part":"charge","fade":true,"keys":[[0,0],[0.06,0.7],[0.2,1],[0.47,1],[0.5,0]]},
{"part":"burning","fade":true,"keys":[[0.47,0],[0.51,1],[0.6,0.9],[0.7,0.45],[0.78,0]]},
{"part":"burnt","fade":true,"keys":[[0,0.25],[0.04,0],[0.62,0],[0.76,1],[0.9,0.9]]},
{"part":"spark","fade":true,"keys":[[0.455,0],[0.47,1],[0.5,1],[0.53,0]]}
]}
"""#

    private static let heart = #"""
{"title":"The heart","cycle":4,"parts":[{"id":"right-atrium","shape":"blob","balls":[[-1.25,0.85,-0.05,0.62],[-1.2,0.45,0.0,0.55]],"wall":0.1,"mat":"tissue","color":"#8a86c9","label":"Right atrium","tag":[-1.7,0.8,0.1],"apart":[-1.5,0.5,0],"cut":"z>0.1"},
{"id":"left-atrium","shape":"blob","balls":[[0.25,0.95,-0.85,0.6],[0.75,0.9,-0.85,0.5]],"wall":0.1,"mat":"tissue","color":"#e08a80","label":"Left atrium","tag":[1.05,1.05,-0.6],"apart":[1.1,1.0,-0.8],"cut":"z>-0.55"},
{"id":"right-ventricle","shape":"blob","balls":[[-0.75,-0.35,0.3,0.68],[-0.3,-0.85,0.42,0.58],[0.15,-1.3,0.4,0.42],[-0.35,0.1,0.5,0.46]],"wall":0.13,"mat":"tissue","color":"#9a7fc0","label":"Right ventricle","tag":[-1.05,-0.8,0.5],"apart":[-1.1,-0.7,0.9],"cut":"z>0.52"},
{"id":"left-ventricle","shape":"blob","balls":[[0.55,-0.38,-0.3,0.76],[0.72,-1.0,-0.18,0.66],[0.86,-1.55,0,0.46]],"wall":0.27,"mat":"tissue","color":"#b9473f","label":"Left ventricle","tag":[1.42,-0.7,0],"apart":[1.5,-0.7,0],"cut":"z>-0.12"},
{"id":"aorta","shape":"pipe","path":[[0.42,0.2,-0.25],[0.12,0.75,-0.12],[-0.22,1.35,-0.02],[-0.25,1.95,-0.05],[0.05,2.4,-0.2],[0.5,2.42,-0.5],[0.82,2.05,-0.85],[0.88,1.4,-1.5],[0.88,0,-1.65],[0.8,-1.9,-1.6]],"r":0.29,"hole":0.22619999999999998,"mat":"tissue","color":"#d8453f","label":"Aorta","tag":[-0.25,2.0,0.2],"apart":[0,1.5,-0.3]},
{"id":"arch-1","shape":"pipe","path":[[-0.05,2.45,-0.22],[-0.11,3.0,-0.22]],"r":0.1,"hole":0.07800000000000001,"mat":"tissue","color":"#d8453f","apart":[0,1.5,-0.3]},
{"id":"arch-2","shape":"pipe","path":[[0.25,2.45,-0.34],[0.27,3.0,-0.34]],"r":0.1,"hole":0.07800000000000001,"mat":"tissue","color":"#d8453f","apart":[0,1.5,-0.3]},
{"id":"arch-3","shape":"pipe","path":[[0.52,2.45,-0.5],[0.62,3.0,-0.5]],"r":0.1,"hole":0.07800000000000001,"mat":"tissue","color":"#d8453f","apart":[0,1.5,-0.3]},
{"id":"pulmonary-artery","shape":"pipe","path":[[-0.22,0.35,0.52],[0.08,0.95,0.5],[0.38,1.4,0.2],[0.55,1.6,-0.15]],"r":[0.28,0.27,0.26,0.25],"hole":0.21840000000000004,"mat":"tissue","color":"#5b7fd6","label":"Pulmonary artery","tag":[0.25,1.25,0.55],"apart":[0.5,1.0,1.2]},
{"id":"to-left-lung","shape":"pipe","path":[[0.5,1.55,-0.1],[1.1,1.72,-0.4],[1.8,1.75,-0.55]],"r":0.17,"hole":0.13260000000000002,"mat":"tissue","color":"#5b7fd6","apart":[0.5,1.0,1.2]},
{"id":"to-right-lung","shape":"pipe","path":[[0.5,1.55,-0.15],[-0.3,1.62,-0.5],[-1.1,1.62,-0.5],[-1.95,1.6,-0.45]],"r":0.17,"hole":0.13260000000000002,"mat":"tissue","color":"#5b7fd6","apart":[0.5,1.0,1.2]},
{"id":"upper-vena-cava","shape":"pipe","path":[[-1.28,2.75,-0.1],[-1.3,1.9,-0.1],[-1.27,1.2,-0.05]],"r":0.25,"hole":0.195,"mat":"tissue","color":"#5b7fd6","label":"Upper vena cava","tag":[-1.35,2.3,0.1],"apart":[-1.5,1.4,0]},
{"id":"lower-vena-cava","shape":"pipe","path":[[-1.25,-2.7,-0.75],[-1.22,-0.8,-0.65],[-1.22,0.25,-0.25]],"r":0.27,"hole":0.2106,"mat":"tissue","color":"#5b7fd6","label":"Lower vena cava","tag":[-1.3,-2.5,-0.5],"apart":[-1.5,-0.6,-0.4]},
{"id":"pulmonary-vein-1","shape":"pipe","path":[[-1.9,1.05,-1.0],[-0.8,1.05,-1.05],[0,1.0,-0.95]],"r":0.13,"hole":0.1014,"mat":"tissue","color":"#d8453f","apart":[1.1,1.0,-1.6]},
{"id":"pulmonary-vein-2","shape":"pipe","path":[[-1.9,0.65,-1.0],[-0.8,0.72,-1.05],[0,0.8,-0.95]],"r":0.13,"hole":0.1014,"mat":"tissue","color":"#d8453f","apart":[1.1,1.0,-1.6]},
{"id":"pulmonary-vein-3","shape":"pipe","path":[[1.95,1.1,-0.9],[1.1,1.0,-0.9]],"r":0.13,"hole":0.1014,"mat":"tissue","color":"#d8453f","label":"Pulmonary veins","tag":[1.7,1.1,-0.8],"apart":[1.1,1.0,-1.6]},
{"id":"pulmonary-vein-4","shape":"pipe","path":[[1.95,0.65,-0.9],[1.1,0.8,-0.9]],"r":0.13,"hole":0.1014,"mat":"tissue","color":"#d8453f","apart":[1.1,1.0,-1.6]},
{"id":"tricuspid-valve","shape":"group","at":[-1.0,0.12,0.1],"turn":[0,0,35],"label":"Tricuspid valve","tag":[0,0,0],"apart":[-1.3,-0.1,0.5]},
{"id":"tricuspid-valve-ring","in":"tricuspid-valve","shape":"torus","r":0.36,"thick":0.035,"mat":"tissue","color":"#f3e3c3"},
{"id":"tricuspid-valve-a","in":"tricuspid-valve","shape":"box","size":[0.34559999999999996,0.035,0.54],"at":[-0.18,0,0],"round":0.015,"mat":"tissue","color":"#fbf0d6"},
{"id":"tricuspid-valve-b","in":"tricuspid-valve","shape":"box","size":[0.34559999999999996,0.035,0.54],"at":[0.18,0,0],"round":0.015,"mat":"tissue","color":"#fbf0d6"},
{"id":"mitral-valve","shape":"group","at":[0.52,0.38,-0.55],"turn":[-25,0,-8],"label":"Mitral valve","tag":[0,0,0],"apart":[1.3,0.2,-0.4]},
{"id":"mitral-valve-ring","in":"mitral-valve","shape":"torus","r":0.34,"thick":0.035,"mat":"tissue","color":"#f3e3c3"},
{"id":"mitral-valve-a","in":"mitral-valve","shape":"box","size":[0.3264,0.035,0.51],"at":[-0.17,0,0],"round":0.015,"mat":"tissue","color":"#fbf0d6"},
{"id":"mitral-valve-b","in":"mitral-valve","shape":"box","size":[0.3264,0.035,0.51],"at":[0.17,0,0],"round":0.015,"mat":"tissue","color":"#fbf0d6"},
{"id":"pulmonary-valve","shape":"group","at":[-0.2,0.42,0.52],"turn":[0,0,153],"label":"Pulmonary valve","tag":[0,0,0],"apart":[0,0.3,1.1]},
{"id":"pulmonary-valve-ring","in":"pulmonary-valve","shape":"torus","r":0.24,"thick":0.035,"mat":"tissue","color":"#f3e3c3"},
{"id":"pulmonary-valve-a","in":"pulmonary-valve","shape":"box","size":[0.2304,0.035,0.36],"at":[-0.12,0,0],"round":0.015,"mat":"tissue","color":"#fbf0d6"},
{"id":"pulmonary-valve-b","in":"pulmonary-valve","shape":"box","size":[0.2304,0.035,0.36],"at":[0.12,0,0],"round":0.015,"mat":"tissue","color":"#fbf0d6"},
{"id":"aortic-valve","shape":"group","at":[0.34,0.34,-0.22],"turn":[0,0,208],"label":"Aortic valve","tag":[0,0,0],"apart":[0.5,0.6,-0.2]},
{"id":"aortic-valve-ring","in":"aortic-valve","shape":"torus","r":0.25,"thick":0.035,"mat":"tissue","color":"#f3e3c3"},
{"id":"aortic-valve-a","in":"aortic-valve","shape":"box","size":[0.24,0.035,0.375],"at":[-0.125,0,0],"round":0.015,"mat":"tissue","color":"#fbf0d6"},
{"id":"aortic-valve-b","in":"aortic-valve","shape":"box","size":[0.24,0.035,0.375],"at":[0.125,0,0],"round":0.015,"mat":"tissue","color":"#fbf0d6"},
{"id":"in-from-body","shape":"flow","path":[[-1.28,2.7,-0.1],[-1.28,1.4,-0.05],[-1.2,0.7,0],[-1.0,0.12,0.1],[-0.65,-0.45,0.3],[-0.2,-0.95,0.42]],"r":0.06,"count":12,"during":[0.52,0.13],"color":"#2f56c4"},
{"id":"in-from-below","shape":"flow","path":[[-1.25,-2.6,-0.75],[-1.22,-0.8,-0.65],[-1.2,0.35,-0.2],[-1.0,0.12,0.1],[-0.65,-0.45,0.3]],"r":0.06,"count":9,"during":[0.52,0.13],"color":"#2f56c4"},
{"id":"out-to-lungs","shape":"flow","path":[[-0.2,-0.9,0.42],[-0.35,-0.1,0.5],[-0.2,0.42,0.52],[0.08,0.95,0.5],[0.42,1.45,0.15],[1.1,1.72,-0.4],[1.8,1.75,-0.55]],"r":0.06,"count":11,"during":[0.2,0.5],"color":"#2f56c4"},
{"id":"in-from-lungs","shape":"flow","path":[[1.9,1.1,-0.9],[1.0,0.98,-0.88],[0.6,0.8,-0.75],[0.52,0.35,-0.55],[0.75,-0.4,-0.3],[0.86,-1.1,-0.12]],"r":0.06,"count":11,"during":[0.52,0.13],"color":"#e8211b"},
{"id":"out-to-body","shape":"flow","path":[[0.85,-1.1,-0.12],[0.6,-0.3,-0.25],[0.34,0.34,-0.22],[0.0,0.95,-0.08],[-0.24,1.7,-0.04],[0.05,2.4,-0.2],[0.5,2.42,-0.5],[0.82,2.05,-0.85],[0.88,1.2,-1.5]],"r":0.06,"count":13,"during":[0.2,0.5],"color":"#e8211b"}],"motion":[{"part":"tricuspid-valve-a","spin":[0,0,1],"about":[-0.3528,0,0],"keys":[[0,-55],[0.1,-60],[0.15,0],[0.5,0],[0.56,-65],[0.75,-45]]},
{"part":"tricuspid-valve-b","spin":[0,0,1],"about":[0.3528,0,0],"keys":[[0,55],[0.1,60],[0.15,0],[0.5,0],[0.56,65],[0.75,45]]},
{"part":"mitral-valve-a","spin":[0,0,1],"about":[-0.3332,0,0],"keys":[[0,-55],[0.1,-60],[0.15,0],[0.5,0],[0.56,-65],[0.75,-45]]},
{"part":"mitral-valve-b","spin":[0,0,1],"about":[0.3332,0,0],"keys":[[0,55],[0.1,60],[0.15,0],[0.5,0],[0.56,65],[0.75,45]]},
{"part":"pulmonary-valve-a","spin":[0,0,1],"about":[-0.2352,0,0],"keys":[[0,0],[0.18,0],[0.24,-62],[0.4,-55],[0.48,0],[0.9,0]]},
{"part":"pulmonary-valve-b","spin":[0,0,1],"about":[0.2352,0,0],"keys":[[0,0],[0.18,0],[0.24,62],[0.4,55],[0.48,0],[0.9,0]]},
{"part":"aortic-valve-a","spin":[0,0,1],"about":[-0.245,0,0],"keys":[[0,0],[0.18,0],[0.24,-62],[0.4,-55],[0.48,0],[0.9,0]]},
{"part":"aortic-valve-b","spin":[0,0,1],"about":[0.245,0,0],"keys":[[0,0],[0.18,0],[0.24,62],[0.4,55],[0.48,0],[0.9,0]]},
{"part":"right-atrium","grow":[1,1,1],"about":[-1.2,0.5,0],"keys":[[0,-0.02],[0.08,-0.09],[0.16,0],[0.5,0.04],[0.7,0]]},
{"part":"left-atrium","grow":[1,1,1],"about":[0.5,0.7,-0.8],"keys":[[0,-0.02],[0.08,-0.09],[0.16,0],[0.5,0.04],[0.7,0]]},
{"part":"right-ventricle","grow":[1,1,1],"about":[-0.4,0.1,0.35],"keys":[[0,0.02],[0.14,0.03],[0.34,-0.1],[0.48,-0.08],[0.65,0]]},
{"part":"left-ventricle","grow":[1,1,1],"about":[0.65,0.1,-0.3],"keys":[[0,0.02],[0.14,0.03],[0.34,-0.1],[0.48,-0.08],[0.65,0]]}]}
"""#
}
