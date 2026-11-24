function [t,v1,v2] = get_rigol_csv(filename,varargin)
% function [t,v1,v2] = get_rigol_csv(filename,varargin)
% 
% estrarre dati (t, v1, v2) da un file filename.csv generato dall'oscilloscopio 
% Rigol MS02102A
%
% format [t, {V}] (unica matrice con tutti i dati, con t in colonna 1]
%    se presente 1 canale [t,v], se sono presenti 2 canali [t, v1, v2]
%
% opzione 'no_talk' spegne report a video
%
% wjwiv 20201020
% dv 20211011

talk = true; 

if length(varargin)>0
    for jj=1:length(varargin)
        if strcmp(varargin{jj},'no_talk')
            talk = false;
        end
    end
end

dat = csvread([filename '.csv'],3);
tdat = csvread([filename '.csv'],0,1,[0,1,1,1]);

if talk
    disp([' File ' filename '.csv, ' int2str(size(dat,1)) ' punti con ' ... 
        int2str(size(dat,2)) ' colonne']);
end

v1 = dat(:,1);

if size(dat,2)>1
    v2 = dat(:,2);
else
    v2 = []; 
end

toff = tdat(1); DT = tdat(2); t = (1:numel(v1))'*DT + toff;

Ncol = size(dat,2);
% levare ultima colonna (se solo zero)
if sum(dat(:,Ncol) == zeros(size(dat,1),1)) == size(dat,1)
    dat = dat(:,1:Ncol-1);
    if talk 
        disp(' rimuovere ultima colonna di zero');
    end
end

end
