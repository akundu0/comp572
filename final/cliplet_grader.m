function out = cliplet_grader(videoFile, outFile)
% CLIPLET_GRADER  Non-interactive cliplet (masks are hardcoded below).
%
%   out = cliplet_grader('input.mp4')              % returns H x W x 3 x T uint8
%   out = cliplet_grader('input.mp4','cliplet.mp4') % also writes a video
%
% The mask polygons, still frame and loop ranges in the config section were
% produced by running the interactive cliplet.m once and pasting the block
% it prints. Polygons are normalized (0..1 of width/height), so the result
% does not depend on the resolution used here.
%
% Requires the Image Processing Toolbox.

    if nargin < 2, outFile = ''; end

    %% ===== CONFIG (paste the block printed by cliplet.m here) =====
    cfg.maxWidth  = 480;     % small for Grader speed/memory (independent of mask)
    cfg.seconds   = 6;
    cfg.matchBand = 8;
    cfg.match     = 1;
    cfg.refWidth  = 960;     % width used in the interactive run (feather/band are scaled from it)

    cfg.stillIdx = 60;
    cfg.feather = 12;  cfg.crossfade = 8;

    cfg.stillIdx = 160;
cfg.feather = 12;  
cfg.crossfade = 8;
cfg.regions(1).poly = [ ...
    0.3021 0.2984; ...
    0.3240 0.2703; ...
    0.3573 0.2523; ...
    0.3760 0.2477; ...
    0.4458 0.2492; ...
    0.4552 0.2383; ...
    0.4802 0.2297; ...
    0.5333 0.1977; ...
    0.5885 0.1539; ...
    0.6125 0.1437; ...
    0.6750 0.1398; ...
    0.7281 0.1523; ...
    0.7740 0.1727; ...
    0.8219 0.2070; ...
    0.8708 0.2555; ...
    0.8896 0.2828; ...
    0.8979 0.3133; ...
    0.9073 0.4195; ...
    0.9073 0.4742; ...
    0.8958 0.5211; ...
    0.8438 0.5711; ...
    0.7990 0.5922; ...
    0.7458 0.6062; ...
    0.6979 0.6125; ...
    0.6323 0.6125; ...
    0.5938 0.6062; ...
    0.5510 0.6062; ...
    0.4917 0.6281; ...
    0.4615 0.6336; ...
    0.4292 0.6336; ...
    0.4062 0.6289; ...
    0.3708 0.6141; ...
    0.3354 0.5891; ...
    0.3104 0.5492; ...
    0.3042 0.5156; ...
    0.3094 0.3531; ...
    0.3021 0.2984; ...
];
cfg.regions(1).s = 60;  cfg.regions(1).e = 160;
% ===== end =====

    %% ===== END CONFIG =====

    %% Load video (downscaled, even dimensions)
    vr = VideoReader(videoFile);
    fps = vr.FrameRate;
    sc = min(1, cfg.maxWidth / vr.Width);
    H = round(vr.Height * sc);  H = H - mod(H, 2);
    W = round(vr.Width  * sc);  W = W - mod(W, 2);
    buf = {};
    while hasFrame(vr)
        f = readFrame(vr);
        if ndims(f) == 2, f = repmat(f, [1 1 3]); end
        if size(f, 1) ~= H || size(f, 2) ~= W, f = imresize(f, [H W]); end
        buf{end+1} = f; %#ok<AGROW>
    end
    frames = cat(4, buf{:});
    clear buf
    N = size(frames, 4);

    stillIdx = min(max(cfg.stillIdx, 1), N);
    stillS = single(frames(:, :, :, stillIdx));

    %% Build regions from the hardcoded polygons
    K = numel(cfg.regions);
    regions = struct('alpha', {}, 's', {}, 'e', {}, 'ov', {}, 'ring', {}, 'sig', {});
    for k = 1:K
        xy = cfg.regions(k).poly;
        mask = poly2mask(xy(:, 1) * W, xy(:, 2) * H, H, W);

        if cfg.feather > 0
            alpha = imgaussfilt(single(mask), cfg.feather * W / cfg.refWidth);
        else
            alpha = single(mask);
        end

        s = min(max(cfg.regions(k).s, 1), N);
        e = min(max(cfg.regions(k).e, 1), N);
        if s > e, [s, e] = deal(e, s); end
        n = e - s + 1;

        se = strel('disk', max(1, round(cfg.matchBand * W / cfg.refWidth)));
        [rr, cc] = find(mask);

        regions(k).alpha = alpha;
        regions(k).s  = s;
        regions(k).e  = e;
        regions(k).ov = min(cfg.crossfade, floor(n / 2));
        regions(k).ring = single(imdilate(mask, se) & ~imerode(mask, se));
        regions(k).sig  = 0.15 * max(max(rr) - min(rr), max(cc) - min(cc));
    end

    %% Render
    T = max(1, round(cfg.seconds * fps));
    out = zeros(H, W, 3, T, 'uint8');
    for t = 0:T-1
        o = stillS;
        for k = 1:K
            lf = loopFrame(frames, regions(k), t);
            if cfg.match > 0
                lf = matchToStill(lf, stillS, regions(k), cfg.match);
            end
            A = regions(k).alpha;
            o = o .* (1 - A) + lf .* A;
        end
        out(:, :, :, t + 1) = uint8(o);
    end

    %% Optional video file
    if ~isempty(outFile)
        try
            vw = VideoWriter(outFile, 'MPEG-4');
        catch
            vw = VideoWriter(outFile, 'Motion JPEG AVI');
        end
        vw.FrameRate = fps;
        open(vw);
        writeVideo(vw, out);
        close(vw);
    end
end

%% ------------------------------------------------------------------------
function f = loopFrame(frames, reg, t)
    s = reg.s; e = reg.e; ov = reg.ov;
    n = e - s + 1;
    L = n - ov;
    p = mod(t, L);
    a = s + p;
    f = single(frames(:, :, :, a));
    if p < ov
        w = (p + 1) / (ov + 1);
        f = (1 - w) * single(frames(:, :, :, a + L)) + w * f;
    end
end

%% ------------------------------------------------------------------------
function lf = matchToStill(lf, stillS, reg, strength)
    ring = reg.ring;
    sig  = max(reg.sig, 2);
    num  = imgaussfilt((stillS - lf) .* ring, sig);
    den  = imgaussfilt(ring, sig);
    lf = lf + strength * (num ./ max(den, 1e-3));
end
