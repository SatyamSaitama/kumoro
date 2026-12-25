import Foundation

/// When a lesson is taught with a 3D model, and how the teacher is told to write one.
enum KumoroModelPrompt {
    /// Asked for in so many words, or one of the ready-made models. "3D printing" and "3D glasses" are subjects.
    static func wanted(_ goal: String) -> Bool {
        let g = goal.lowercased()
        if g.range(of: #"\b(?:not|no|without|instead of)\s+(?:in |a |the |any )*3\s?-?d\b"#, options: .regularExpression) != nil { return false }
        return g.range(of: #"\b(?:in|a|using|with) (?:3\s?-?d|three[- ]dimensions?|three[- ]dimensional)\b(?! (?:print|glasses|game|movie|film))|\b3\s?-?d (?:model|view|diagram|version|explanation|lesson)\b"#,
                       options: .regularExpression) != nil || KumoroReadyModel.fitting(goal) != nil
    }

    static func lesson(goal: String) -> String {
        let ready = KumoroReadyModel.fitting(goal)
        let scene = ready.map { """
            A checked model of this is ready. Your first line must be exactly:
            MODEL: {"use":"\($0.name)"}
            \($0.guide)
            """ } ?? format
        return """
        Request: \(goal)
        Teach this as a short lesson around ONE 3D model on a sheet of paper that the learner can turn. Write the model first, \
        then 4 to 7 steps. For each step write exactly:
        STEP: <what you say: ONE spoken sentence, at most 20 words, plain and warm>
        VIEW: {"show":["part ids this is about"],"look":[degrees round, degrees up],"on":["part to centre on"],"zoom":1.6,\
        "phase":[0.25,0.5],"note":"2. Compression"}
        Every VIEW field is optional. look: 0 is the front, 90 from the right, 180 the back; up 10 to 25 is usual, and stay \
        between -40 and 40 round while a cut-away front has to be seen. zoom 1 is the whole model. phase plays only that part \
        of the cycle, a single number holds still there. "apart":1 takes the model apart, "hide":["id"] removes a part. \
        note is at most 6 words. Start with the whole model (no show), then one idea per step, and end on the whole model again.
        \(scene)
        No svg, no other text.
        """
    }

    private static let format = """
    First line: MODEL: {"title":"…","cycle":4,"parts":[…],"motion":[…]} as one JSON object, at most 60 parts. x is right, y up, \
    z toward the viewer; use any unit, keep the whole model about 6 across, and get proportions and connections right: parts \
    that touch in life must touch here. Use enough parts to look like the real thing (usually 15 to 40), several of what comes \
    in numbers (a branching airway, a cluster of air sacs, teeth on a gear), and a different colour for each job.
    A part: {"id":"piston","shape":"cylinder","r":1,"h":1.2,"at":[0,3,0],"turn":[90,0,0],"mat":"metal","color":"#c3cad2","label":"Piston"}
    Shapes: box size[w,h,d]; cylinder r,h; tube r,hole,h; cone r,top,h; sphere r or [rx,ry,rz], wall; capsule r,h; torus r,thick; \
    lathe profile[[radius,height],…]; plate outline[[x,y],…],h; pipe path[[x,y,z],…],r,hole; blob balls[[x,y,z,r],…],wall \
    (soft bodies such as organs); flow path,r,count,during[from,to] (moving beads: blood, water, current); group (others join it \
    with "in":"id", and then sit in its coordinates). Lengths run along y before turn; cylinder, tube, cone and capsule may take \
    "from":[x,y,z],"to":[x,y,z] instead of at, turn and h.
    mat: metal, plastic, glass, tissue, rubber. "cut":"z>0" opens a part to show inside. "alpha":0.3 makes it see-through. \
    "apart":[x,y,z] is where it goes when taken apart. Label only the 4 to 10 parts you talk about, 1 to 3 words each.
    Motion shares one loop from 0 to 1 (cycle is its seconds): {"part":"fan","spin":[0,1,0],"turns":2}, \
    {"part":"valve","slide":[0,-1,0],"keys":[[0,0],[0.2,0.4],[0.4,0]]}, {"part":"lung","grow":[1,1,1],"keys":[[0,0],[0.5,0.15]]}, \
    {"part":"spark","fade":true,"keys":[[0.4,0],[0.5,1],[0.6,0]]}, and for engines \
    {"crank":"crank","rod":"rod","piston":"piston","throw":1,"length":3.4,"turns":2}.
    Example of a whole model: MODEL: {"title":"A lever","cycle":4,"parts":[{"id":"pivot","shape":"cone","r":0.7,"h":1,"at":[0,0.5,0],\
    "mat":"rubber","label":"Pivot"},{"id":"arm","shape":"group","at":[0,1.05,0]},{"id":"beam","in":"arm","shape":"box","size":[6,0.18,0.8],\
    "mat":"metal","label":"Beam"},{"id":"load","in":"arm","shape":"box","size":[0.9,0.9,0.9],"at":[-1.5,0.55,0],"color":"#e03131","label":"Load"}],\
    "motion":[{"part":"arm","spin":[0,0,1],"keys":[[0,-8],[0.5,8]]}]}
    """
}
