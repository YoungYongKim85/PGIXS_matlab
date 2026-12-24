function [energy, source] = findPGIXSLastEnergy(imagePath)
% findPGIXSLastEnergy  Photon energy [keV] of the last saved calibration.
%
% Detector files record no energy. The image's own *_standard.json comes
% first, then the newest in its folder, then the newest in the folders beside
% it (the beamline keeps one folder per date). NaN and '' when there is none.
% Same rule as last_saved_energy in PGIXS_python.

    energy = NaN; source = '';
    [folder, name] = fileparts(imagePath);
    patterns = {fullfile(folder, [name, '_standard.json']), ...
        fullfile(folder, '*_standard.json'), ...
        fullfile(fileparts(folder), '*', '*_standard.json')};
    for ii = 1:numel(patterns)
        files = dir(patterns{ii});
        [~, order] = sort([files.datenum], 'descend');
        for jj = order
            jsonFile = fullfile(files(jj).folder, files(jj).name);
            try
                saved = jsondecode(fileread(jsonFile));
                % The wavelength only gives 8.9499 for 8.95 keV.
                value = round(12.398419843320026 / double(saved.wavelength), 3);
                if isfield(saved, 'Energy') && isnumeric(saved.Energy) && isscalar(saved.Energy) ...
                        && isfinite(saved.Energy) && saved.Energy > 0
                    value = double(saved.Energy);
                end
            catch
                continue;
            end
            if isscalar(value) && isfinite(value) && value > 0
                energy = value; source = jsonFile;
                return;
            end
        end
    end
end
