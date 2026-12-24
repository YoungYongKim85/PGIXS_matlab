function [center, sigma, visible] = findPGIXSBeamCenter(img)
% findPGIXSBeamCenter  Beam center from the rings of a SAXS/WAXS standard.
%
%   [center, sigma, visible] = findPGIXSBeamCenter(img)
%
%   Global search: needs no starting center. Port of PGIXS_python
%   calibration/beamcenter.py. center = [column, row], 1-based. sigma is its
%   uncertainty in pixels. visible is the azimuth share of the most complete
%   clear ring; under 0.55 the center may be off by up to 1 px.
%   Detector gaps must be NaN; they are excluded, never interpolated.
%   Errors with PGIXS:NoReliableCenter when the rings do not pin the center.

    maxSigma = 0.3;     % px; standards give 0.03-0.07
    minSNR = 30;        % real standards give > 400, pure noise 4
    minAzimuth = 0.4;

    img = double(img);
    good = isfinite(img) & img >= 0 & img < 2^31;
    good = ~(conv2(double(~good), ones(3), 'same') > 0);
    if mean(good(:)) < 0.05
        noCenter('almost no usable pixels');
    end
    img(~good) = 0;

    peaks = coarseCenters(img, good);

    % 4x4 binned pixels for the first, wide steps
    n = blockSum(double(good), 4);
    [yb, xb] = find(n == 16);
    vb = blockSum(img, 4);
    vb = sqrt(vb(n == 16) / 16);
    xb = (xb - 1) * 4 + 2.5;
    yb = (yb - 1) * 4 + 2.5;
    best = -inf;
    for k = 1:size(peaks, 1)
        s = ringSharpness(xb, yb, vb, peaks(k, :));
        if s > best
            best = s;
            center = peaks(k, :);
        end
    end

    [y, x] = find(good);
    v = sqrt(img(good));
    % half steps at the end: full ones can flip between two positions about 0.3 px apart
    blurs = [6 3 3 0 zeros(1, 8)];
    steps = [1 1 1 1 0.5 * ones(1, 8)];
    for k = 1:numel(blurs)
        if blurs(k) > 0
            b = bandShifts(xb, yb, vb, center, blurs(k));
        else
            b = bandShifts(x, y, v, center, 0);
        end
        if size(b, 1) < 3
            noCenter('too few rings');
        end
        [d, sigma] = combineBands(b);
        center = center + steps(k) * min(max(d, -10), 10);
        if blurs(k) == 0 && hypot(d(1), d(2)) < 0.02
            break;
        end
    end
    if ~(hypot(d(1), d(2)) <= 0.3 && max(sigma) <= maxSigma)
        noCenter(sprintf('last step %.2f px, sigma %.2f px', hypot(d(1), d(2)), max(sigma)));
    end
    [snr, visible] = ringEvidence(x, y, v, center, minSNR);
    if ~(snr >= minSNR && visible >= minAzimuth)
        noCenter(sprintf('ring signal/noise %.0f, %.0f%% of the ring visible', snr, 100 * visible));
    end
end

function noCenter(reason)
    error('PGIXS:NoReliableCenter', 'no reliable center: %s', reason);
end

function peaks = coarseCenters(img, good)
% Every ring edge points at the center: let the gradient lines vote.
    k = 4;
    n = blockSum(double(good), k);
    m = double(n >= k * k / 2);
    v = sqrt(blockSum(img, k) ./ max(n, 1)) .* m;
    f = blur2(v, 1.5) ./ max(blur2(m, 1.5), 1e-3);
    [gx, gy] = gradient(f);
    g = hypot(gx, gy);
    ok = m > 0;
    for it = 1:4
        ok = conv2(double(ok), [0 1 0; 1 1 1; 0 1 0], 'same') == 5;
    end
    if ~any(ok(:))
        noCenter('almost no usable pixels');
    end
    % rank against the neighbourhood so faint outer rings vote as well as bright inner ones
    rel = g ./ (blur2(g .* ok, 12) ./ max(blur2(double(ok), 12), 1e-3) + 1e-6);
    rel(~ok) = 0;
    % row-major order, so the thinning below keeps the same pixels as Python
    [xx, yy] = find((rel > max(1.2, linearQuantile(rel(ok), 0.7))).');
    if numel(yy) > 40000
        keep = 1:floor(numel(yy) / 20000):numel(yy);
        yy = yy(keep);
        xx = xx(keep);
    end
    i = sub2ind(size(g), yy, xx);
    ux = gx(i) ./ g(i);
    uy = gy(i) ./ g(i);
    [H, W] = size(v);
    pad = floor(H / 4);  % the center may lie off the detector
    Hp = H + 2 * pad;
    Wp = W + 2 * pad;
    acc = zeros(Hp * Wp, 1);
    for t = floor(-(H + W) / 2):2:(floor((H + W) / 2) - 1)
        if abs(t) < 5
            continue;
        end
        px = round(xx + t * ux) + pad;
        py = round(yy + t * uy) + pad;
        in = px >= 1 & px <= Wp & py >= 1 & py <= Hp;
        acc = acc + accumarray((px(in) - 1) * Hp + py(in), 1, [Hp * Wp, 1]);
    end
    acc = blur2(reshape(acc, Hp, Wp), 1.5);
    acc = acc - blur2(acc, 12);
    peaks = zeros(5, 2);
    for p = 1:5
        [~, i] = max(acc(:));
        [py, px] = ind2sub([Hp, Wp], i);
        peaks(p, :) = ([px, py] - pad - 0.5) * k + 0.5;
        acc(max(py - 8, 1):min(py + 8, Hp), max(px - 8, 1):min(px + 8, Wp)) = -inf;
    end
end

function b = bandShifts(x, y, v, c, blur)
% Center shift seen by each radial band around c: rows of
% [r, dx, dy, var_x, var_y, cov_xy].
    band = 48;   % radial width (px) of the independent ring fits
    nth = 120;   % angular sectors
    b = zeros(0, 6);
    dx = x - c(1);
    dy = y - c(2);
    r = hypot(dx, dy);
    nr = floor(max(r)) + 1;
    cell = floor(r) + 1 + nr * mod(floor((atan2(dy, dx) / (2 * pi) + 0.5) * nth), nth);
    total = @(q) reshape(accumarray(cell, q, [nr * nth, 1]), nr, nth);
    n = total(1);
    I = total(v) ./ max(n, 1);
    R = total(r) ./ max(n, 1);  % the true mean radius keeps half-covered cells at gaps unbiased
    if blur > 0
        d = blurColumns(n, blur) + 1e-9;
        I = blurColumns(I .* n, blur) ./ d;
        R = blurColumns(R .* n, blur) ./ d;
    end
    I(n == 0) = NaN;
    seen = sum(n > 0, 2);
    rows = find(seen >= nth / 6);
    if numel(rows) < band
        return;
    end
    P = interpClamped(rows, median(I(rows, :), 2, 'omitnan'), (1:nr).');
    Ps = blurColumns(P, 1);
    dP = gradient(Ps);
    ddP = gradient(dP);
    % start past the beamstop edge: it is a circle too, but not centered on the beam
    start = pastBeamstop(Ps);
    th = ((0:nth-1) + 0.5) / nth * 2 * pi - pi;
    cs = repmat(cos(th), band, 1);
    sn = repmat(sin(th), band, 1);
    mid = (1:nr).' - 0.5;
    % r0 is the 1-based first row of the band
    for r0 = max(start, rows(1)):band/2:(rows(end) - band/2 - 1)
        s = r0:min(r0 + band - 1, nr);
        Is = I(s, :);
        ns = n(s, :);
        use = ns > 0 & seen(s) >= nth / 6;
        % drop sectors shadowed by the beamstop or its holder
        use = use & abs(Is - P(s)) < max(0.35 * P(s), 1);
        if nnz(use) < 300
            continue;
        end
        Rs = R(s, :);
        rr = Rs(use);
        p = interpClamped(mid, P, rr);
        dp = interpClamped(mid, dP, rr);
        ddp = interpClamped(mid, ddP, rr);
        z = (rr - (r0 - 1)) / band - 0.5;
        C = cs(1:numel(s), :);
        C = C(use);
        S = sn(1:numel(s), :);
        S = S(use);
        % shift, plus what may vary with azimuth without moving the center:
        % background and its slope, ring brightness (p) and ring width (ddp)
        base = [ones(size(C)), C, S, C.^2 - S.^2, 2 * C .* S];
        A = [-dp .* C, -dp .* S, base, base .* z, dp, ...
            base(:, 2:end) .* (p - mean(p)), base(:, 1:3) .* ddp];
        scale = sqrt(mean(A.^2, 1)) + 1e-12;
        A = A ./ scale;
        e0 = Is(use) - p;
        w0 = sqrt(ns(use));
        w = w0;
        for it = 1:6
            M = A .* w;
            G = M.' * M;
            G = pinv(G, 1e-10 * norm(G));
            q = G * (M.' * (e0 .* w));
            e = (e0 - A * q) .* w0;
            sg = 1.4826 * median(abs(e)) + 1e-9;
            w = w0 .* max(1 - (e / (4.5 * sg)).^2, 0);
        end
        % neighbouring cells are correlated after blurring, so sigma is relative, not absolute
        covariance = G * sg^2 ./ (scale.' * scale);
        q = q ./ scale.';
        b(end + 1, :) = [r0 - 1 + band / 2, q(1), q(2), ...
            covariance(1, 1), covariance(2, 2), covariance(1, 2)]; %#ok<AGROW>
    end
end

function [d0, sigma] = combineBands(b)
% Robust fit of band shift = d0 + k r^2 -> d0 (the beam) and its sigma.
% A detector tilted by tau displaces a ring of radius r by about
% tau r^2 / distance, so only the r -> 0 limit is the beam position.
    nb = size(b, 1);
    W = zeros(2, 2, nb);
    for i = 1:nb
        % floor: no single band may dominate
        W(:, :, i) = inv([b(i, 4), b(i, 6); b(i, 6), b(i, 5)] + eye(2) * 0.05^2);
    end
    d = b(:, 2:3);
    r2 = (b(:, 1) / 1000).^2;
    % px of drift at r = 1000 px; pins k when rings span little radius
    prior = diag([0 0 1 1]) / 1.5^2;
    [~, order] = sort(b(:, 4) + b(:, 5));
    q = [median(d(order(1:max(3, floor(nb / 3))), :), 1), 0, 0].';
    chi = zeros(nb, 1);
    for it = 1:30
        T = prior;
        rhs = zeros(4, 1);
        for i = 1:nb
            X = [eye(2), eye(2) * r2(i)];
            e = d(i, :).' - X * q;
            chi(i) = sqrt(e.' * W(:, :, i) * e);
            w = 1 / (1 + (chi(i) / 2)^2);
            T = T + w * (X.' * W(:, :, i) * X);
            rhs = rhs + w * (X.' * W(:, :, i) * d(i, :).');
        end
        q = T \ rhs;
    end
    w = 1 ./ (1 + (chi / 2).^2);
    covariance = inv(T);
    sigma = sqrt([covariance(1, 1), covariance(2, 2)] * max(1, sum(w .* chi.^2) / sum(w) / 2));
    d0 = q(1:2).';
end

function s = ringSharpness(x, y, v, c)
% Share of the pixel variance that rings around c explain, after removing
% the smooth radial trend.
    i = floor(hypot(x - c(1), y - c(2))) + 1;
    n = accumarray(i, 1);
    p = accumarray(i, v) ./ max(n, 1);
    s = sum(n .* (p - blurColumns(p, 15)).^2) / sum(n);
end

function [snr, visible] = ringEvidence(x, y, v, c, minSNR)
% Signal/noise of the clearest rings around c, and the azimuth share of the
% most complete clear ring.
    nth = 120;
    dx = x - c(1);
    dy = y - c(2);
    i = floor(hypot(dx, dy)) + 1;
    n = accumarray(i, 1);
    m = max(n, 1);
    p = accumarray(i, v) ./ m;
    variance = accumarray(i, v.^2) ./ m - p.^2;
    ringSNR = n .* (p - blurColumns(p, 15)).^2 ./ (variance + 1e-9);
    ok = n > 50;
    ok(1:min(pastBeamstop(blurColumns(p .* ok, 1)) + 14, numel(ok))) = false;
    snr = 0;
    visible = 0;
    if ~any(ok)
        return;
    end
    th = mod(floor((atan2(dy, dx) / (2 * pi) + 0.5) * nth), nth) + 1;
    seen = mean(accumarray([i, th], 1, [numel(n), nth]) > 0, 2);
    snr = linearQuantile(ringSNR(ok), 0.95);
    visible = max([0; seen(ok & ringSNR > minSNR)]);
end

function i = pastBeamstop(p)
    i = find(p >= 0.5 * max(p), 1);
    while i < numel(p) && p(i + 1) > p(i)
        i = i + 1;
    end
end

function s = blockSum(a, k)
    h = floor(size(a, 1) / k);
    w = floor(size(a, 2) / k);
    s = reshape(sum(sum(reshape(a(1:h*k, 1:w*k), k, h, k, w), 1), 3), h, w);
end

function g = gaussKernel(sigma)
    x = (-floor(4 * sigma + 0.5):floor(4 * sigma + 0.5)).';
    g = exp(-x.^2 / (2 * sigma^2));
    g = g / sum(g);
end

function out = blur2(a, sigma)
% scipy gaussian_filter(mode='constant')
    g = gaussKernel(sigma);
    out = conv2(g, g, a, 'same');
end

function out = blurColumns(a, sigma)
% scipy gaussian_filter1d(axis=0, mode='reflect')
    g = gaussKernel(sigma);
    n = size(a, 1);
    r = (numel(g) - 1) / 2;
    i = mod((1 - r:n + r) - 1, 2 * n) + 1;
    i(i > n) = 2 * n + 1 - i(i > n);
    out = conv2(g, 1, a(i, :), 'valid');
end

function v = interpClamped(x, y, q)
    v = interp1(x, y, min(max(q, x(1)), x(end)));
end

function v = linearQuantile(a, p)
% numpy's default quantile (MATLAB's own uses a different definition)
    a = sort(a(:));
    v = interp1([(1:numel(a)).'; numel(a) + 1], [a; a(end)], 1 + p * (numel(a) - 1));
end
