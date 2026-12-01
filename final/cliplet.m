function cliplet(videoFile, varargin)
% CLIPLET  Convert a video into a cliplet (part still image, part looping video).
%
%   cliplet                      % prompts for a video file
%   cliplet('input.mp4')
%   cliplet('input.mp4','OutFile','out.mp4','Seconds',8,'Gif',true)
%
% Workflow
%   1. Pick the frame that will serve as the static background (slider).
%   2. Draw one or more regions (freehand outline, double-click to finish).
%      Each region stays dynamic; everything else is frozen to the still frame.
%   3. For every region the program automatically finds a loop (start/end
%      frames) whose last frame transitions smoothly back to its first frame.
%      You can accept or edit the frame numbers in a dialog.
%      Tip: setting start = end freezes that region at a different moment.
%   4. The cliplet is rendered with feathered mask edges and a temporal
%      crossfade at the loop seam, written to a video (and optional GIF),
%      then previewed.
%
% Options (name/value)
%   'OutFile'   output video name                  (default 'cliplet.mp4')
%   'Seconds'   length of the output in seconds    (default 6)
%   'MaxWidth'  frames are downscaled to this width (default 960)
%   'Feather'   gaussian sigma for mask edges, px  (default 12)
%   'Match'     0..1 strength of seam color/brightness matching (default 1, 0 = off)
%   'MatchBand' px band around the mask edge used for matching (default 8)
%   'Crossfade' frames blended at the loop seam    (default 8)
%   'MinLoop'   shortest allowed auto loop, frames (default 15)
%   'Gif'       also write a GIF                   (default false)
%
% Requires the Image Processing Toolbox.

    p = inputParser;
    addParameter(p, 'OutFile',   'cliplet.mp4', @(x) ischar(x) || isstring(x));
    addParameter(p, 'Seconds',   6,   @isnumeric);
    addParameter(p, 'MaxWidth',  960, @isnumeric);
    addParameter(p, 'Feather',   12,  @isnumeric);
    addParameter(p, 'Match',     1,   @isnumeric);   % 0 = off, 1 = full seam matching
    addParameter(p, 'MatchBand', 8,   @isnumeric);   % px band around mask edge used for matching
    addParameter(p, 'Crossfade', 8,   @isnumeric);
    addParameter(p, 'MinLoop',   15,  @isnumeric);
    addParameter(p, 'Gif',       false, @islogical);
    parse(p, varargin{:});
    o = p.Results;
    o.OutFile = char(o.OutFile);

    if nargin < 1 || isempty(videoFile)
        [f, d] = uigetfile({'*.mp4;*.mov;*.avi;*.m4v', 'Video files'});
        if isequal(f, 0), return; end
        videoFile = fullfile(d, f);
    end

    %% 1. Load video
    fprintf('Loading %s ...\n', videoFile);
    [frames, fps] = loadVideo(videoFile, o.MaxWidth);
    [H, W, ~, N] = size(frames);
    fprintf('  %d frames, %dx%d, %.2f fps\n', N, W, H, fps);

    %% 2. Choose the still (background) frame
    stillIdx = pickFrame(frames);
    still = frames(:, :, :, stillIdx);

    %% 3. Draw masks
    masks = {};
    while true
        m = drawMask(still, numel(masks) + 1, masks);
        if nnz(m) >= 20
            masks{end+1} = m; %#ok<AGROW>
        else
            warning('Region was empty and was ignored.');
        end
        if isempty(masks)
            choice = 'Add another';
        else
            choice = questdlg('Add another region?', 'Cliplet', ...
                              'Add another', 'Done', 'Done');
        end
        if ~strcmp(choice, 'Add another'), break; end
    end
    K = numel(masks);

    %% 4. Find a loop for each region
    s = zeros(1, K); e = zeros(1, K);
    for k = 1:K
        [s(k), e(k)] = findLoop(frames, masks{k}, o.MinLoop);
        fprintf('Region %d: auto loop frames %d to %d (%d frames)\n', ...
                k, s(k), e(k), e(k) - s(k) + 1);
    end

    prompts = cell(1, 2*K); defs = cell(1, 2*K);
    for k = 1:K
        prompts{2*k-1} = sprintf('Region %d start frame (1-%d)', k, N);
        prompts{2*k}   = sprintf('Region %d end frame (1-%d)',   k, N);
        defs{2*k-1} = num2str(s(k));
        defs{2*k}   = num2str(e(k));
    end
    answ = inputdlg(prompts, 'Loop ranges (auto-detected; edit or accept)', 1, defs);
    if ~isempty(answ)
        for k = 1:K
            a = round(str2double(answ{2*k-1}));
            b = round(str2double(answ{2*k}));
            if isnan(a) || isnan(b), continue; end
            a = min(max(a, 1), N); b = min(max(b, 1), N);
            s(k) = min(a, b); e(k) = max(a, b);
        end
    end

    printGraderConfig(stillIdx, masks, s, e, H, W, o);

    %% 5. Build region structs (feathered alpha + loop range)
    regions = struct('alpha', {}, 's', {}, 'e', {}, 'ov', {}, 'ring', {}, 'sig', {});
    for k = 1:K
        if o.Feather > 0
            alpha = imgaussfilt(single(masks{k}), o.Feather);
        else
            alpha = single(masks{k});
        end
        n = e(k) - s(k) + 1;
        regions(k).alpha = alpha;
        regions(k).s  = s(k);
        regions(k).e  = e(k);
        regions(k).ov = min(o.Crossfade, floor(n / 2));

        % Band straddling the mask edge: where the moving frame and the
        % still frame must agree. Used to estimate a smooth color/brightness
        % correction (an approximation of Poisson / seamless cloning).
        se = strel('disk', max(1, round(o.MatchBand)));
        regions(k).ring = single(imdilate(masks{k}, se) & ~imerode(masks{k}, se));
        [rr, cc] = find(masks{k});
        regions(k).sig = 0.15 * max(max(rr) - min(rr), max(cc) - min(cc));
    end

    %% 6. Render
    T = max(1, round(o.Seconds * fps));
    vw = VideoWriter(o.OutFile, 'MPEG-4');
    vw.FrameRate = fps;
    vw.Quality = 95;
    open(vw);
    stillS = single(still);
    gifFile = [regexprep(o.OutFile, '\.[^.]*$', ''), '.gif'];

    fprintf('Rendering %d frames ...\n', T);
    for t = 0:T-1
        out = stillS;
        for k = 1:K
            lf = loopFrame(frames, regions(k), t);
            if o.Match > 0
                lf = matchToStill(lf, stillS, regions(k), o.Match);
            end
            A = regions(k).alpha;               % H x W, broadcasts over channels
            out = out .* (1 - A) + lf .* A;
        end
        out = uint8(out);
        writeVideo(vw, out);

        if o.Gif
            [idx, map] = rgb2ind(out, 256);
            if t == 0
                imwrite(idx, map, gifFile, 'gif', 'LoopCount', inf, ...
                        'DelayTime', 1 / fps);
            else
                imwrite(idx, map, gifFile, 'gif', 'WriteMode', 'append', ...
                        'DelayTime', 1 / fps);
            end
        end
    end
    close(vw);
    fprintf('Wrote %s', o.OutFile);
    if o.Gif, fprintf(' and %s', gifFile); end
    fprintf('\n');

    %% 7. Preview
    try
        implay(o.OutFile);
    catch
        disp('Open the output file in any video player to preview.');
    end
end

%% ------------------------------------------------------------------------
function [frames, fps] = loadVideo(file, maxW)
    vr = VideoReader(file);
    fps = vr.FrameRate;
    sc = min(1, maxW / vr.Width);
    H = round(vr.Height * sc);
    W = round(vr.Width * sc);
    H = H - mod(H, 2);                 % even dimensions for MPEG-4
    W = W - mod(W, 2);
    buf = {};
    while hasFrame(vr)
        f = readFrame(vr);
        if ndims(f) == 2, f = repmat(f, [1 1 3]); end
        if size(f, 1) ~= H || size(f, 2) ~= W
            f = imresize(f, [H W]);
        end
        buf{end+1} = f; %#ok<AGROW>
    end
    frames = cat(4, buf{:});
end

%% ------------------------------------------------------------------------
function idx = pickFrame(frames)
% Slider UI to choose the static background frame.
    N = size(frames, 4);
    mid = round(N / 2);
    fig = figure('Name', 'Pick the still (background) frame', ...
                 'NumberTitle', 'off', 'MenuBar', 'none');
    ax = axes('Parent', fig, 'Position', [0 0.1 1 0.9]);
    im = imshow(frames(:, :, :, mid), 'Parent', ax);
    title(ax, sprintf('Frame %d / %d', mid, N));

    if N > 1
        step = [1/(N-1), min(1, 10/(N-1))];
    else
        step = [1 1];
    end
    sld = uicontrol(fig, 'Style', 'slider', 'Units', 'normalized', ...
        'Position', [0.05 0.02 0.65 0.05], 'Min', 1, 'Max', max(N, 2), ...
        'Value', mid, 'SliderStep', step);
    uicontrol(fig, 'Style', 'pushbutton', 'Units', 'normalized', ...
        'Position', [0.75 0.015 0.2 0.06], 'String', 'Use this frame', ...
        'Callback', @(~, ~) uiresume(fig));

    update = @(~, ~) set(im, 'CData', frames(:, :, :, round(sld.Value)));
    title_update = @(~, ~) title(ax, sprintf('Frame %d / %d', round(sld.Value), N));
    sld.Callback = @(a, b) cellfun(@(f) f(a, b), {update, title_update});
    try
        addlistener(sld, 'ContinuousValueChange', ...
            @(a, b) cellfun(@(f) f(a, b), {update, title_update}));
    catch
    end

    uiwait(fig);
    if ~isvalid(fig), error('Frame selection window was closed.'); end
    idx = round(sld.Value);
    close(fig);
end

%% ------------------------------------------------------------------------
function m = drawMask(img, k, prev)
% Interactive freehand mask. Previously chosen regions are tinted red.
    disp_img = img;
    for i = 1:numel(prev)
        r = disp_img(:, :, 1);
        r(prev{i}) = r(prev{i}) + 80;    % uint8 saturating add
        disp_img(:, :, 1) = r;
    end
    fig = figure('Name', sprintf('Region %d', k), 'NumberTitle', 'off');
    imshow(disp_img);
    title(sprintf(['Region %d: drag to outline the area that should keep moving.\n' ...
                   'Double-click inside the outline to confirm.'], k));
    if exist('drawfreehand', 'file')
        h = drawfreehand(gca, 'Color', 'y', 'FaceAlpha', 0.15);
        wait(h);
        m = createMask(h);
    else
        m = roipoly(img);                 % polygon fallback for old versions
    end
    if isvalid(fig), close(fig); end
    m = logical(m);
end

%% ------------------------------------------------------------------------
function [s, e] = findLoop(frames, mask, minLen)
% Find start/end frames [s, e] so that frame e+1 looks like frame s inside
% the mask, i.e. jumping from e back to s is nearly invisible. Longer loops
% are slightly favored (cost divided by sqrt(length)) so we do not just pick
% the shortest possible loop.
    N = size(frames, 4);
    minLen = max(2, min(minLen, floor(N / 2)));

    [r, c] = find(mask);
    r1 = min(r); r2 = max(r); c1 = min(c); c2 = max(c);
    sub = mask(r1:r2, c1:c2);
    idx = find(sub);
    if numel(idx) > 4000
        idx = idx(round(linspace(1, numel(idx), 4000)));
    end

    G = zeros(numel(idx), N, 'single');
    for i = 1:N
        g = mean(single(frames(r1:r2, c1:c2, :, i)), 3);
        G(:, i) = g(idx);
    end
    sq = sum(G .^ 2, 1);
    D = (sq' + sq - 2 * (G' * G)) / size(G, 1);   % mean squared difference
    D(D < 0) = 0;

    best = inf; s = 1; e = N;
    for i = 1:(N - minLen)
        js = (i + minLen):N;                      % js = e + 1
        cost = D(i, js) ./ sqrt(js - i);
        [v, ix] = min(cost);
        if v < best
            best = v; s = i; e = js(ix) - 1;
        end
    end
end

%% ------------------------------------------------------------------------
function f = loopFrame(frames, reg, t)
% Frame of a looping region at output time t, with a temporal crossfade so
% the jump from the last loop frame back to the first is hidden.
%   Source range [s, e] has n frames, output loop length L = n - ov.
%   For the first ov output frames, blend frame(s+p+L) -> frame(s+p).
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
% Remove the visible mask edge by adding a smooth correction field to the
% moving frame so that, along the mask boundary, it agrees with the still.
%   1. d = still - frame, measured only in a thin band around the edge.
%   2. Spread d smoothly over the whole frame by normalized convolution
%      (blur(d .* ring) ./ blur(ring)); this is a cheap stand-in for the
%      harmonic interpolation used in Poisson blending.
%   3. Add the (smooth) correction to the frame. Sparks and fine detail
%      are untouched; only the low-frequency glow / color offset changes.
    ring = reg.ring;
    sig  = max(reg.sig, 2);
    num  = imgaussfilt((stillS - lf) .* ring, sig);
    den  = imgaussfilt(ring, sig);
    corr = num ./ max(den, 1e-3);
    lf = lf + strength * corr;
end

%% ------------------------------------------------------------------------
function printGraderConfig(stillIdx, masks, s, e, H, W, o)
% Prints masks as normalized polygons (fractions of width/height) so they
% can be hardcoded in a non-interactive script at any resolution.
    fprintf('\n%% ===== Paste into cliplet_grader.m (config section) =====\n');
    fprintf('cfg.stillIdx = %d;\n', stillIdx);
    fprintf('cfg.feather = %g;  cfg.crossfade = %d;\n', o.Feather, o.Crossfade);
    for k = 1:numel(masks)
        B = bwboundaries(masks{k}, 'noholes');
        [~, big] = max(cellfun(@numel, B));
        b = B{big};                                  % [row col]
        xy = reducepoly([b(:, 2), b(:, 1)], 0.004);  % simplify outline
        xy = xy ./ [W H];                            % normalize to 0..1
        fprintf('cfg.regions(%d).poly = [ ...\n', k);
        fprintf('    %.4f %.4f; ...\n', xy');
        fprintf('];\n');
        fprintf('cfg.regions(%d).s = %d;  cfg.regions(%d).e = %d;\n', k, s(k), k, e(k));
    end
    fprintf('%% ===== end =====\n\n');
end