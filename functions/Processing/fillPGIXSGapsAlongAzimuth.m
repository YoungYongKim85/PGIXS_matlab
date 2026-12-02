function [mu, effCoverage] = fillPGIXSGapsAlongAzimuth(data, prep)
% fillPGIXSGapsAlongAzimuth  Radius-bin mean with missing azimuth filled in.
%
% Dropping gap pixels biases the ring mean wherever the intensity depends
% on azimuth (GIWAXS, oriented samples): the gap removes one azimuth range,
% and that range changes with radius. A ring varies slowly along azimuth
% but sharply along radius, so each radius bin is split into 0.5 deg
% azimuth bins, the empty ones are linearly interpolated from their
% measured neighbours on the same radius, and the bins are averaged with
% their geometric pixel counts as weights. Interpolating the 2D image
% across the gap instead would overwrite a ring inside the gap with the
% background on either side.
%
% A missing run wider than 60 deg between measured neighbours (beam stop
% arm, the half below the horizon, the end of a sector) is left out, as
% without filling. With no missing pixels the result equals the plain mean.
%
% prep comes from buildPGIXSRadiusBinMap and must keep the gap pixels in
% its geometry (they are NaN in data). effCoverage counts measured plus
% filled geometry pixels. Same algorithm as PGIXS_python
% averaging/radial.py: _fill_gaps_along_azimuth.

    nChi = 720;
    maxSpan = 60 / 360 * nChi;
    nBins = prep.n_bins;
    mu = nan(nBins, 1);
    effCoverage = zeros(nBins, 1);
    if nBins < 1 || isempty(prep.geom_lin)
        return;
    end

    [row, col] = ind2sub(size(data), prep.geom_lin(:));
    chi = atan2(double(row) - double(prep.center(2)), double(col) - double(prep.center(1)));
    chiBin = min(floor((chi + pi) / (2 * pi) * nChi), nChi - 1) + 1;
    radiusBin = double(prep.bin_idx_geom(:));
    inMap = radiusBin >= 1;

    vals = double(data(prep.geom_lin(:)));
    finite = inMap & isfinite(vals);
    sz = [nBins, nChi];
    footprint = accumarray([radiusBin(inMap), chiBin(inMap)], 1, sz);
    counts = accumarray([radiusBin(finite), chiBin(finite)], 1, sz);
    sums = accumarray([radiusBin(finite), chiBin(finite)], vals(finite), sz);
    measuredMask = counts > 0;
    meanMap = nan(sz);
    meanMap(measuredMask) = sums(measuredMask) ./ counts(measuredMask);

    need = footprint > 0 & ~measuredMask;
    for ii = find(any(need, 2)).'
        measured = find(measuredMask(ii, :));
        nMeasured = numel(measured);
        if nMeasured < 2
            continue;
        end
        target = find(need(ii, :));
        nLeft = sum(measured(:) <= target, 1);          % measured bins at or before each target
        left = measured(mod(nLeft - 1, nMeasured) + 1);   % wraps to the last measured bin
        right = measured(mod(nLeft, nMeasured) + 1);
        span = mod(right - left, nChi);
        keep = span <= maxSpan;
        wRight = mod(target(keep) - left(keep), nChi) ./ span(keep);
        meanMap(ii, target(keep)) = meanMap(ii, left(keep)) .* (1 - wRight) + meanMap(ii, right(keep)) .* wRight;
    end

    filled = isfinite(meanMap);
    weight = footprint .* filled;
    meanMap(~filled) = 0;
    total = sum(weight, 2);
    hasData = total > 0;
    weightedSum = sum(meanMap .* weight, 2);
    mu(hasData) = weightedSum(hasData) ./ total(hasData);
    effCoverage = total ./ max(sum(footprint, 2), 1);
end
